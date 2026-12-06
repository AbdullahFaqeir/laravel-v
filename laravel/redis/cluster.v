module redis

import context
import sync
import time

const slots = 16384

// Cluster sends each command to the node that holds its key's slot,
// learning the slots from CLUSTER SLOTS and following MOVED and ASK.
@[heap]
struct Cluster {
	seeds []Options
mut:
	mu      &sync.Mutex = sync.new_mutex()
	nodes   map[string]&Node
	owner   []string
	learned bool
	closed  bool
}

// new_cluster_client returns a client of the cluster whose nodes seeds
// name. It connects on its first command.
pub fn new_cluster_client(seeds []Options) &Client {
	return &Client{
		cluster: &Cluster{
			seeds: seeds
			owner: []string{len: slots}
		}
	}
}

// parse_cluster_url reads a cluster node's URL, as go-redis's
// ParseClusterURL does: redis:// or rediss://, without a database.
pub fn parse_cluster_url(raw string) !Options {
	opts := parse_url(raw)!
	if opts.network == 'unix' {
		return error('redis: invalid URL scheme: unix')
	}
	if opts.db != 0 {
		return error('redis: cluster does not support database selection')
	}
	return opts
}

// key_slot is the cluster slot of a key: CRC16 of the key, or of its hash
// tag, the text between its first { and the } after it, when that isn't
// empty.
pub fn key_slot(key string) int {
	mut hashed := key
	if start := key.index('{') {
		if end := key[start + 1..].index('}') {
			if end > 0 {
				hashed = key[start + 1..start + 1 + end]
			}
		}
	}
	return int(crc16(hashed.bytes()) % slots)
}

// crc16 is CRC-16/XMODEM, which Redis Cluster hashes keys with.
fn crc16(data []u8) u16 {
	mut crc := u16(0)
	for b in data {
		crc ^= u16(b) << 8
		for _ in 0 .. 8 {
			if crc & 0x8000 != 0 {
				crc = (crc << 1) ^ 0x1021
			} else {
				crc <<= 1
			}
		}
	}
	return crc
}

// key_of is the key a command routes by, or '' for one without a key.
fn key_of(args []string) string {
	if args.len < 2 {
		return ''
	}
	name := args[0].to_upper()
	if name in ['EVAL', 'EVALSHA'] {
		return if args.len > 3 && args[2] != '0' { args[3] } else { '' }
	}
	if name in ['PING', 'FLUSHDB', 'FLUSHALL', 'KEYS', 'CLUSTER', 'INFO', 'DBSIZE', 'SCRIPT',
		'CLIENT', 'ECHO', 'TIME'] {
		return ''
	}
	return args[1]
}

fn (mut c Cluster) node(addr string) &Node {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if found := c.nodes[addr] {
		return found
	}
	seed := c.seeds[0]
	host := addr.all_before_last(':').trim('[]')
	n := &Node{
		opts: Options{
			...seed
			addr: addr
			host: host
			port: addr.all_after_last(':').int()
			db:   0
		}
	}
	c.nodes[addr] = n
	return n
}

// learn reads the slots' owners from the first seed that answers.
fn (mut c Cluster) learn(ctx context.Context) ! {
	mut last := IError(error('redis: the cluster has no nodes'))
	for seed in c.seeds {
		mut n := c.node(seed.addr)
		reply := n.do(ctx, 0, ['CLUSTER', 'SLOTS']) or {
			last = err
			continue
		}
		mut owner := []string{len: slots}
		for entry in reply.list()! {
			fields := entry.list()!
			if fields.len < 3 {
				continue
			}
			start := fields[0].int()!
			end := fields[1].int()!
			master := fields[2].list()!
			mut ip := master[0].text()!
			if ip == '' {
				ip = seed.host
			}
			port := master[1].int()!
			addr := if ip.contains(':') { '[${ip}]:${port}' } else { '${ip}:${port}' }
			for slot in start .. end + 1 {
				owner[slot] = addr
			}
		}
		c.mu.lock()
		c.owner = owner
		c.learned = true
		c.mu.unlock()
		return
	}
	return last
}

fn (mut c Cluster) node_for(ctx context.Context, key string) !&Node {
	c.mu.lock()
	learned := c.learned
	c.mu.unlock()
	if !learned {
		c.learn(ctx)!
	}
	if key == '' {
		return c.node(c.seeds[0].addr)
	}
	c.mu.lock()
	addr := c.owner[key_slot(key)]
	c.mu.unlock()
	if addr == '' {
		return c.node(c.seeds[0].addr)
	}
	return c.node(addr)
}

fn (mut c Cluster) do(ctx context.Context, block time.Duration, args []string) !Value {
	mut n := c.node_for(ctx, key_of(args))!
	for _ in 0 .. 5 {
		value := n.do(ctx, block, args) or {
			if err is ServerError {
				words := err.message.split(' ')
				if words.len == 3 && words[0] == 'MOVED' {
					c.mu.lock()
					c.owner[words[1].int()] = words[2]
					c.mu.unlock()
					n = c.node(words[2])
					continue
				}
				if words.len == 3 && words[0] == 'ASK' {
					mut asked := c.node(words[2])
					replies := asked.pipe(ctx, [['ASKING'], args], false)!
					if e := replies[1].err {
						return e
					}
					return replies[1].value
				}
			}
			return err
		}
		return value
	}
	return error('redis: too many cluster redirects')
}

fn (mut c Cluster) pipe(ctx context.Context, commands [][]string, transaction bool) ![]Reply {
	if transaction {
		mut key := ''
		for command in commands {
			key = key_of(command)
			if key != '' {
				break
			}
		}
		mut n := c.node_for(ctx, key)!
		return n.pipe(ctx, commands, true)
	}
	mut replies := []Reply{}
	for command in commands {
		value := c.do(ctx, 0, command) or {
			replies << Reply{
				err: err
			}
			continue
		}
		replies << Reply{
			value: value
		}
	}
	return replies
}

// masters returns the nodes that own slots.
fn (mut c Cluster) masters(ctx context.Context) ![]&Node {
	c.learn(ctx)!
	c.mu.lock()
	mut seen := map[string]bool{}
	for addr in c.owner {
		if addr != '' {
			seen[addr] = true
		}
	}
	c.mu.unlock()
	mut out := []&Node{}
	for addr, _ in seen {
		out << c.node(addr)
	}
	return out
}

fn (mut c Cluster) close() {
	c.mu.lock()
	c.closed = true
	mut nodes := c.nodes.values()
	c.mu.unlock()
	for mut node in nodes {
		node.close()
	}
}

// for_each_master runs f with a client of each master node of a cluster,
// or with the client itself for a single server, as FLUSHDB needs.
pub fn (mut c Client) for_each_master(ctx context.Context, f fn (mut node Client) !) ! {
	mut cluster := c.cluster or {
		f(mut c)!
		return
	}
	for node in cluster.masters(ctx)! {
		mut single := &Client{
			node: node
		}
		f(mut single)!
	}
}
