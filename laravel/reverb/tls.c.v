module reverb

import net
import net.mbedtls
import os
import sync
import time

#include "@VMODROOT/reverb/tls_check.h"

fn C.reverb_tls_check_pair(cert &char, key &char) int
fn C.mbedtls_ssl_get_bytes_avail(ssl &C.mbedtls_ssl_context) uint

// TlsConfig is the certificate chain and private key the server serves
// wss:// and https:// with, as PEM text.
pub struct TlsConfig {
	certificate string
	key         string
}

// tls_config reads the certificate chain in the PEM file certificate, and
// the private key in the PEM file key, or in certificate's file when key
// is empty. Relative paths are under base.
pub fn tls_config(certificate string, key string, base string) !TlsConfig {
	cert_path := resolve(base, certificate)
	chain := os.read_file(cert_path) or {
		return error('failed to read the TLS certificate `${cert_path}`: ${err.msg()}')
	}
	certificates := pem_blocks(chain, fn (kind string) bool {
		return kind == 'CERTIFICATE'
	})
	if certificates == '' {
		return error('`${cert_path}` holds no TLS certificate')
	}
	is_key := fn (kind string) bool {
		return kind.ends_with('PRIVATE KEY')
	}
	mut private_key := ''
	if key == '' {
		private_key = pem_blocks(chain, is_key)
		if private_key == '' {
			return error('`${cert_path}` holds no private key; set `REVERB_SERVER_TLS_KEY` to the key\'s file')
		}
	} else {
		key_path := resolve(base, key)
		text := os.read_file(key_path) or {
			return error('failed to read the TLS private key `${key_path}`: ${err.msg()}')
		}
		private_key = pem_blocks(text, is_key)
		if private_key == '' {
			return error('`${key_path}` holds no private key')
		}
	}
	ret := C.reverb_tls_check_pair(&char(certificates.str), &char(private_key.str))
	if ret != 0 {
		return error("the TLS certificate and private key don't belong together: mbedtls error -0x${(-ret):04x}")
	}
	return TlsConfig{
		certificate: certificates
		key:         private_key
	}
}

fn resolve(base string, path string) string {
	if os.is_abs_path(path) {
		return path
	}
	return os.join_path(base, path)
}

// pem_blocks returns the PEM blocks in text whose type is wanted, one
// after the other.
fn pem_blocks(text string, wanted fn (kind string) bool) string {
	mut out := []string{}
	mut rest := text
	for {
		start := rest.index('-----BEGIN ') or { break }
		kind_end := rest[start + 11..].index('-----') or { break }
		kind := rest[start + 11..start + 11 + kind_end]
		end_marker := '-----END ${kind}-----'
		end := rest.index(end_marker) or { break }
		if end < start {
			break
		}
		if wanted(kind) {
			out << rest[start..end + end_marker.len]
		}
		rest = rest[end + end_marker.len..]
	}
	return out.join('\n')
}

// TlsListener accepts TLS connections. Each finishes its handshake on its
// own thread, the first time it's read or written.
@[heap]
pub struct TlsListener {
	address string
mut:
	listener &mbedtls.SSLListener = unsafe { nil }
}

// listen_tls listens for TLS connections on address with the certificate
// and key of config, offering HTTP/1.1, which browsers open WebSockets
// over.
//
// net.mbedtls doesn't say which port it bound, so port 0 picks a free one
// first, by binding a TCP listener for a moment.
pub fn listen_tls(address string, config TlsConfig) !&TlsListener {
	mut bound := address
	if address.ends_with(':0') {
		mut probe := net.listen_tcp(.ip, address)!
		found := probe.addr()!
		probe.close() or {}
		bound = found.str()
	}
	l := mbedtls.new_ssl_listener(bound, mbedtls.SSLConnectConfig{
		cert:                   config.certificate
		cert_key:               config.key
		in_memory_verification: true
		alpn_protocols:         ['http/1.1']
	})!
	return &TlsListener{
		address:  bound
		listener: l
	}
}

fn (mut l TlsListener) accept(timeout time.Duration) !Stream {
	conn := l.listener.accept_raw_with_timeout(timeout)!
	return &TlsStream{
		conn: conn
	}
}

fn (mut l TlsListener) close() {
	l.listener.shutdown() or {}
}

// addr returns the address the listener listens on.
pub fn (mut l TlsListener) addr() string {
	return l.address
}

// handshake_timeout is how long a connection may take to finish its TLS
// handshake.
const handshake_timeout = 10 * time.second

// read_slice is how long a read holds the connection, so a write waits at
// most that long: mbedtls's connections can't read and write at once.
const read_slice = 20 * time.millisecond

// TlsStream is a TLS connection. Its lock lets one thread read and
// another write.
@[heap]
struct TlsStream {
mut:
	conn           &mbedtls.SSLConn = unsafe { nil }
	mu             &sync.Mutex      = sync.new_mutex()
	handshaken     bool
	closed         bool
	read_deadline  time.Time
	write_deadline time.Time
}

// ready finishes the handshake, once. The caller holds s.mu.
fn (mut s TlsStream) ready() ! {
	if s.closed {
		return error('the connection is closed')
	}
	if !s.handshaken {
		s.conn.complete_handshake(handshake_timeout)!
		s.handshaken = true
	}
}

fn (mut s TlsStream) read(mut buf []u8) !int {
	s.mu.lock()
	s.ready() or {
		s.mu.unlock()
		return err
	}
	s.mu.unlock()
	for {
		mut wait := 50 * time.millisecond
		if s.read_deadline.unix() != 0 {
			remaining := s.read_deadline - time.now()
			if remaining <= 0 {
				return net.err_timed_out
			}
			if remaining < wait {
				wait = remaining
			}
		}
		s.mu.lock()
		if s.closed {
			s.mu.unlock()
			return error('the connection is closed')
		}
		pending := C.mbedtls_ssl_get_bytes_avail(&s.conn.ssl)
		s.mu.unlock()
		if pending == 0 {
			s.conn.wait_for_read(wait) or {
				if is_timeout(err) || err.msg().contains('timed out') {
					continue
				}
				return err
			}
		}
		s.mu.lock()
		if s.closed {
			s.mu.unlock()
			return error('the connection is closed')
		}
		s.conn.set_read_deadline(time.now().add(read_slice))
		n := s.conn.read(mut buf) or {
			s.mu.unlock()
			if err.code() == C.MBEDTLS_ERR_SSL_TIMEOUT {
				continue
			}
			return err
		}
		s.mu.unlock()
		return n
	}
	return 0
}

fn (mut s TlsStream) write(buf []u8) !int {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.ready()!
	return s.conn.write(buf)
}

fn (mut s TlsStream) set_read_deadline(t time.Time) {
	s.read_deadline = t
}

fn (mut s TlsStream) set_write_deadline(t time.Time) {
	s.write_deadline = t
}

fn (mut s TlsStream) shutdown() {
	net.shutdown(s.conn.handle)
}

fn (mut s TlsStream) close() {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if s.closed {
		return
	}
	s.closed = true
	s.conn.shutdown() or {}
}
