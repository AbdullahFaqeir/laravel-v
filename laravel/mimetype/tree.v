module mimetype

// The detection tree of gabriel-vasile/mimetype v1.4.16 (tree.go): a node is
// tried only when its parent matched, children in order, the first match wins.
// Generated from tree.go by tools/mimetype/tree.py; edit that instead.

fn t_root() &Mime {
	return node('application/octet-stream', '', any_input, [
		t_xpm(),
		t_seven_z(),
		t_zip(),
		t_pdf(),
		t_fdf(),
		t_ole(),
		t_ps(),
		t_psd(),
		t_p7s(),
		t_ogg(),
		t_png(),
		t_jpg(),
		t_jxl(),
		t_jp2(),
		t_jpx(),
		t_jpm(),
		t_jxs(),
		t_gif(),
		t_webp(),
		t_exe(),
		t_elf(),
		t_ar(),
		t_tar(),
		t_xar(),
		t_bz2(),
		t_fits(),
		t_tiff(),
		t_bmp(),
		t_lotus(),
		t_ico(),
		t_flac(),
		t_midi(),
		t_ape(),
		t_muse_pack(),
		t_amr(),
		t_wav(),
		t_aiff(),
		t_au(),
		t_mpeg(),
		t_quick_time(),
		t_mp4(),
		t_web_m(),
		t_avi(),
		t_flv(),
		t_mkv(),
		t_asf(),
		t_aac(),
		t_voc(),
		t_m3u(),
		t_rmvb(),
		t_gzip(),
		t_class(),
		t_swf(),
		t_crx(),
		t_ttf(),
		t_woff(),
		t_woff2(),
		t_otf(),
		t_ttc(),
		t_eot(),
		t_wasm(),
		t_shx(),
		t_dbf(),
		t_dcm(),
		t_rar(),
		t_djvu(),
		t_mobi(),
		t_lit(),
		t_bpg(),
		t_cbor(),
		t_sqlite3(),
		t_dwg(),
		t_nes(),
		t_lnk(),
		t_macho(),
		t_qcp(),
		t_icns(),
		t_hdr(),
		t_mrc(),
		t_mdb(),
		t_accdb(),
		t_zstd(),
		t_cab(),
		t_rpm(),
		t_xz(),
		t_lzip(),
		t_torrent(),
		t_cpio(),
		t_tzif(),
		t_xcf(),
		t_pat(),
		t_gbr(),
		t_glb(),
		t_cab_is(),
		t_jxr(),
		t_parquet(),
		t_one_note(),
		t_chm(),
		t_wpd(),
		t_dxf(),
		t_grib(),
		t_zlib(),
		t_inf(),
		t_hlp(),
		t_fm(),
		t_bufr(),
		t_pyc(),
		t_pcap(),
		t_mp3(),
		t_text(),
	], [])
}

fn t_xz() &Mime {
	return node('application/x-xz', '.xz', xz, []&Mime{}, []string{})
}

fn t_gzip() &Mime {
	return node('application/gzip', '.gz', gzip, []&Mime{}, ['application/x-gzip', 'application/x-gunzip', 'application/gzipped', 'application/gzip-compressed', 'application/x-gzip-compressed', 'gzip/document'])
}

fn t_seven_z() &Mime {
	return node('application/x-7z-compressed', '.7z', seven_z, []&Mime{}, []string{})
}

fn t_zip() &Mime {
	return node('application/zip', '.zip', zip, [t_docx(), t_pptx(), t_xlsx(), t_epub(), t_apk(), t_jar(), t_odt(), t_ods(), t_odp(), t_odg(), t_odf(), t_odc(), t_sxc(), t_kmz(), t_visio()], ['application/x-zip', 'application/x-zip-compressed'])
}

fn t_tar() &Mime {
	return node('application/x-tar', '.tar', tar, []&Mime{}, []string{})
}

fn t_xar() &Mime {
	return node('application/x-xar', '.xar', xar, []&Mime{}, []string{})
}

fn t_bz2() &Mime {
	return node('application/x-bzip2', '.bz2', bz2, []&Mime{}, []string{})
}

fn t_pdf() &Mime {
	return node('application/pdf', '.pdf', pdf, []&Mime{}, ['application/x-pdf'])
}

fn t_fdf() &Mime {
	return node('application/vnd.fdf', '.fdf', fdf, []&Mime{}, []string{})
}

fn t_xlsx() &Mime {
	return node('application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', '.xlsx', xlsx, []&Mime{}, []string{})
}

fn t_docx() &Mime {
	return node('application/vnd.openxmlformats-officedocument.wordprocessingml.document', '.docx', docx, []&Mime{}, []string{})
}

fn t_pptx() &Mime {
	return node('application/vnd.openxmlformats-officedocument.presentationml.presentation', '.pptx', pptx, []&Mime{}, []string{})
}

fn t_visio() &Mime {
	return node('application/vnd.ms-visio.drawing.main+xml', '.vsdx', visio, []&Mime{}, []string{})
}

fn t_epub() &Mime {
	return node('application/epub+zip', '.epub', epub, []&Mime{}, []string{})
}

fn t_jar() &Mime {
	return node('application/java-archive', '.jar', jar, []&Mime{}, ['application/jar', 'application/jar-archive', 'application/x-java-archive'])
}

fn t_apk() &Mime {
	return node('application/vnd.android.package-archive', '.apk', apk, []&Mime{}, []string{})
}

fn t_ole() &Mime {
	return node('application/x-ole-storage', '', ole, [t_msi(), t_msg(), t_xls(), t_pub(), t_ppt(), t_doc()], []string{})
}

fn t_msi() &Mime {
	return node('application/x-ms-installer', '.msi', msi, []&Mime{}, ['application/x-windows-installer', 'application/x-msi'])
}

fn t_doc() &Mime {
	return node('application/msword', '.doc', doc, []&Mime{}, ['application/vnd.ms-word'])
}

fn t_ppt() &Mime {
	return node('application/vnd.ms-powerpoint', '.ppt', ppt, []&Mime{}, ['application/mspowerpoint'])
}

fn t_pub() &Mime {
	return node('application/vnd.ms-publisher', '.pub', publisher, []&Mime{}, []string{})
}

fn t_xls() &Mime {
	return node('application/vnd.ms-excel', '.xls', xls, []&Mime{}, ['application/msexcel'])
}

fn t_msg() &Mime {
	return node('application/vnd.ms-outlook', '.msg', outlook_msg, []&Mime{}, []string{})
}

fn t_ps() &Mime {
	return node('application/postscript', '.ps', ps, []&Mime{}, []string{})
}

fn t_fits() &Mime {
	return node('application/fits', '.fits', fits, []&Mime{}, ['image/fits'])
}

fn t_ogg() &Mime {
	return node('application/ogg', '.ogg', ogg, [t_ogg_audio(), t_ogg_video()], ['application/x-ogg'])
}

fn t_ogg_audio() &Mime {
	return node('audio/ogg', '.oga', ogg_audio, []&Mime{}, []string{})
}

fn t_ogg_video() &Mime {
	return node('video/ogg', '.ogv', ogg_video, []&Mime{}, []string{})
}

fn t_text() &Mime {
	return node('text/plain', '.txt', text, [t_svg(), t_html(), t_xml(), t_php(), t_js(), t_lua(), t_perl(), t_python(), t_ruby(), t_json(), t_nd_json(), t_rtf(), t_srt(), t_tcl(), t_csv(), t_tsv(), t_v_card(), t_i_calendar(), t_warc(), t_vtt(), t_shell(), t_netpbm(), t_netpgm(), t_netppm(), t_netpam(), t_rfc822(), t_gedcom()], []string{})
}

fn t_xml() &Mime {
	return node('text/xml', '.xml', xml, [t_rss(), t_atom(), t_x3d(), t_kml(), t_xliff(), t_collada(), t_gml(), t_gpx(), t_tcx(), t_amf(), t_threemf(), t_xfdf(), t_owl2(), t_xhtml(), t_cdxxml()], ['application/xml'])
}

fn t_xhtml() &Mime {
	return node('application/xhtml+xml', '.html', xhtml, []&Mime{}, []string{})
}

fn t_json() &Mime {
	return node('application/json', '.json', json, [t_geo_json(), t_har(), t_gltf(), t_cdx_json()], []string{})
}

fn t_har() &Mime {
	return node('application/json', '.har', har, []&Mime{}, []string{})
}

fn t_csv() &Mime {
	return node('text/csv', '.csv', csv, []&Mime{}, []string{})
}

fn t_tsv() &Mime {
	return node('text/tab-separated-values', '.tsv', tsv, []&Mime{}, []string{})
}

fn t_geo_json() &Mime {
	return node('application/geo+json', '.geojson', geo_json, []&Mime{}, []string{})
}

fn t_nd_json() &Mime {
	return node('application/x-ndjson', '.ndjson', nd_json, []&Mime{}, []string{})
}

fn t_cdx_json() &Mime {
	return node('application/vnd.cyclonedx+json', '.json', cdx_json, []&Mime{}, []string{})
}

fn t_html() &Mime {
	return node('text/html', '.html', html, []&Mime{}, []string{})
}

fn t_php() &Mime {
	return node('text/x-php', '.php', php, []&Mime{}, []string{})
}

fn t_rtf() &Mime {
	return node('text/rtf', '.rtf', rtf, []&Mime{}, ['application/rtf'])
}

fn t_js() &Mime {
	return node('text/javascript', '.js', js, []&Mime{}, ['application/x-javascript', 'application/javascript'])
}

fn t_srt() &Mime {
	return node('application/x-subrip', '.srt', srt, []&Mime{}, ['application/x-srt', 'text/x-srt'])
}

fn t_vtt() &Mime {
	return node('text/vtt', '.vtt', vtt, []&Mime{}, []string{})
}

fn t_lua() &Mime {
	return node('text/x-lua', '.lua', lua, []&Mime{}, []string{})
}

fn t_perl() &Mime {
	return node('text/x-perl', '.pl', perl, []&Mime{}, []string{})
}

fn t_python() &Mime {
	return node('text/x-python', '.py', python, []&Mime{}, ['text/x-script.python', 'application/x-python'])
}

fn t_pyc() &Mime {
	return node('application/x-bytecode.python', '.pyc', pyc, []&Mime{}, []string{})
}

fn t_ruby() &Mime {
	return node('text/x-ruby', '.rb', ruby, []&Mime{}, ['application/x-ruby'])
}

fn t_shell() &Mime {
	return node('text/x-shellscript', '.sh', shell, []&Mime{}, ['text/x-sh', 'application/x-shellscript', 'application/x-sh'])
}

fn t_tcl() &Mime {
	return node('text/x-tcl', '.tcl', tcl, []&Mime{}, ['application/x-tcl'])
}

fn t_v_card() &Mime {
	return node('text/vcard', '.vcf', vcard, []&Mime{}, []string{})
}

fn t_i_calendar() &Mime {
	return node('text/calendar', '.ics', icalendar, []&Mime{}, []string{})
}

fn t_svg() &Mime {
	return node('image/svg+xml', '.svg', svg, []&Mime{}, []string{})
}

fn t_rss() &Mime {
	return node('application/rss+xml', '.rss', rss, []&Mime{}, ['text/rss'])
}

fn t_owl2() &Mime {
	return node('application/owl+xml', '.owl', owl2, []&Mime{}, []string{})
}

fn t_atom() &Mime {
	return node('application/atom+xml', '.atom', atom, []&Mime{}, []string{})
}

fn t_x3d() &Mime {
	return node('model/x3d+xml', '.x3d', x3d, []&Mime{}, []string{})
}

fn t_kml() &Mime {
	return node('application/vnd.google-earth.kml+xml', '.kml', kml, []&Mime{}, []string{})
}

fn t_kmz() &Mime {
	return node('application/vnd.google-earth.kmz', '.kmz', kmz, []&Mime{}, []string{})
}

fn t_xliff() &Mime {
	return node('application/x-xliff+xml', '.xlf', xliff, []&Mime{}, []string{})
}

fn t_collada() &Mime {
	return node('model/vnd.collada+xml', '.dae', collada, []&Mime{}, []string{})
}

fn t_gml() &Mime {
	return node('application/gml+xml', '.gml', gml, []&Mime{}, []string{})
}

fn t_gpx() &Mime {
	return node('application/gpx+xml', '.gpx', gpx, []&Mime{}, []string{})
}

fn t_tcx() &Mime {
	return node('application/vnd.garmin.tcx+xml', '.tcx', tcx, []&Mime{}, []string{})
}

fn t_amf() &Mime {
	return node('application/x-amf', '.amf', amf, []&Mime{}, []string{})
}

fn t_threemf() &Mime {
	return node('application/vnd.ms-package.3dmanufacturing-3dmodel+xml', '.3mf', threemf, []&Mime{}, []string{})
}

fn t_cdxxml() &Mime {
	return node('application/vnd.cyclonedx+xml', '.xml', cdx_xml, []&Mime{}, []string{})
}

fn t_png() &Mime {
	return node('image/png', '.png', png, [t_apng()], []string{})
}

fn t_apng() &Mime {
	return node('image/apng', '.apng', apng, []&Mime{}, ['image/vnd.mozilla.apng'])
}

fn t_jpg() &Mime {
	return node('image/jpeg', '.jpg', jpg, []&Mime{}, []string{})
}

fn t_jxl() &Mime {
	return node('image/jxl', '.jxl', jxl, []&Mime{}, []string{})
}

fn t_jp2() &Mime {
	return node('image/jp2', '.jp2', jp2, []&Mime{}, []string{})
}

fn t_jpx() &Mime {
	return node('image/jpx', '.jpf', jpx, []&Mime{}, []string{})
}

fn t_jpm() &Mime {
	return node('image/jpm', '.jpm', jpm, []&Mime{}, ['video/jpm'])
}

fn t_jxs() &Mime {
	return node('image/jxs', '.jxs', jxs, []&Mime{}, []string{})
}

fn t_xpm() &Mime {
	return node('image/x-xpixmap', '.xpm', xpm, []&Mime{}, []string{})
}

fn t_bpg() &Mime {
	return node('image/bpg', '.bpg', bpg, []&Mime{}, []string{})
}

fn t_gif() &Mime {
	return node('image/gif', '.gif', gif, []&Mime{}, []string{})
}

fn t_webp() &Mime {
	return node('image/webp', '.webp', webp, []&Mime{}, []string{})
}

fn t_tiff() &Mime {
	return node('image/tiff', '.tiff', tiff, []&Mime{}, []string{})
}

fn t_bmp() &Mime {
	return node('image/bmp', '.bmp', bmp, []&Mime{}, ['image/x-bmp', 'image/x-ms-bmp'])
}

fn t_lotus() &Mime {
	return node('application/vnd.lotus-1-2-3', '.123', lotus123, []&Mime{}, []string{})
}

fn t_ico() &Mime {
	return node('image/x-icon', '.ico', ico, []&Mime{}, []string{})
}

fn t_icns() &Mime {
	return node('image/x-icns', '.icns', icns, []&Mime{}, []string{})
}

fn t_psd() &Mime {
	return node('image/vnd.adobe.photoshop', '.psd', psd, []&Mime{}, ['image/x-psd', 'application/photoshop'])
}

fn t_heic() &Mime {
	return node('image/heic', '.heic', heic, []&Mime{}, []string{})
}

fn t_heic_seq() &Mime {
	return node('image/heic-sequence', '.heic', heic_sequence, []&Mime{}, []string{})
}

fn t_heif() &Mime {
	return node('image/heif', '.heif', heif, []&Mime{}, []string{})
}

fn t_heif_seq() &Mime {
	return node('image/heif-sequence', '.heif', heif_sequence, []&Mime{}, []string{})
}

fn t_hdr() &Mime {
	return node('image/vnd.radiance', '.hdr', hdr, []&Mime{}, []string{})
}

fn t_avif() &Mime {
	return node('image/avif', '.avif', avif, []&Mime{}, []string{})
}

fn t_mp3() &Mime {
	return node('audio/mpeg', '.mp3', mp3, []&Mime{}, ['audio/x-mpeg', 'audio/mp3'])
}

fn t_flac() &Mime {
	return node('audio/flac', '.flac', flac, []&Mime{}, []string{})
}

fn t_midi() &Mime {
	return node('audio/midi', '.midi', midi, []&Mime{}, ['audio/mid', 'audio/sp-midi', 'audio/x-mid', 'audio/x-midi'])
}

fn t_ape() &Mime {
	return node('audio/ape', '.ape', ape, []&Mime{}, []string{})
}

fn t_muse_pack() &Mime {
	return node('audio/musepack', '.mpc', muse_pack, []&Mime{}, []string{})
}

fn t_wav() &Mime {
	return node('audio/wav', '.wav', wav, []&Mime{}, ['audio/x-wav', 'audio/vnd.wave', 'audio/wave'])
}

fn t_aiff() &Mime {
	return node('audio/aiff', '.aiff', aiff, []&Mime{}, ['audio/x-aiff'])
}

fn t_au() &Mime {
	return node('audio/basic', '.au', au, []&Mime{}, []string{})
}

fn t_amr() &Mime {
	return node('audio/amr', '.amr', amr, []&Mime{}, ['audio/amr-nb'])
}

fn t_aac() &Mime {
	return node('audio/aac', '.aac', aac, []&Mime{}, []string{})
}

fn t_voc() &Mime {
	return node('audio/x-unknown', '.voc', voc, []&Mime{}, []string{})
}

fn t_a_mp4() &Mime {
	return node('audio/mp4', '.mp4', a_mp4, []&Mime{}, ['audio/x-mp4a'])
}

fn t_m4a() &Mime {
	return node('audio/x-m4a', '.m4a', m4a, []&Mime{}, []string{})
}

fn t_m3u() &Mime {
	return node('application/vnd.apple.mpegurl', '.m3u', m3u, []&Mime{}, ['audio/mpegurl', 'application/x-mpegurl'])
}

fn t_m4v() &Mime {
	return node('video/x-m4v', '.m4v', m4v, []&Mime{}, []string{})
}

fn t_mj2() &Mime {
	return node('video/mj2', '.mj2', mj2, []&Mime{}, []string{})
}

fn t_dvb() &Mime {
	return node('video/vnd.dvb.file', '.dvb', dvb, []&Mime{}, []string{})
}

fn t_mp4() &Mime {
	return node('video/mp4', '.mp4', mp4, [t_avif(), t_three_gp(), t_three_g2(), t_a_mp4(), t_mqv(), t_m4a(), t_m4v(), t_heic(), t_heic_seq(), t_heif(), t_heif_seq(), t_mj2(), t_dvb()], []string{})
}

fn t_web_m() &Mime {
	return node('video/webm', '.webm', web_m, []&Mime{}, ['audio/webm'])
}

fn t_mpeg() &Mime {
	return node('video/mpeg', '.mpeg', mpeg, []&Mime{}, []string{})
}

fn t_quick_time() &Mime {
	return node('video/quicktime', '.mov', quick_time, []&Mime{}, []string{})
}

fn t_mqv() &Mime {
	return node('video/quicktime', '.mqv', mqv, []&Mime{}, []string{})
}

fn t_three_gp() &Mime {
	return node('video/3gpp', '.3gp', three_gp, []&Mime{}, ['video/3gp', 'audio/3gpp'])
}

fn t_three_g2() &Mime {
	return node('video/3gpp2', '.3g2', three_g2, []&Mime{}, ['video/3g2', 'audio/3gpp2'])
}

fn t_avi() &Mime {
	return node('video/x-msvideo', '.avi', avi, []&Mime{}, ['video/avi', 'video/msvideo'])
}

fn t_flv() &Mime {
	return node('video/x-flv', '.flv', flv, []&Mime{}, []string{})
}

fn t_mkv() &Mime {
	return node('video/matroska', '.mkv', mkv, []&Mime{}, ['video/x-matroska'])
}

fn t_asf() &Mime {
	return node('video/x-ms-asf', '.asf', asf, []&Mime{}, ['video/asf', 'video/x-ms-wmv'])
}

fn t_rmvb() &Mime {
	return node('application/vnd.rn-realmedia-vbr', '.rmvb', rmvb, []&Mime{}, []string{})
}

fn t_class() &Mime {
	return node('application/x-java-applet', '.class', class, []&Mime{}, []string{})
}

fn t_swf() &Mime {
	return node('application/x-shockwave-flash', '.swf', swf, []&Mime{}, []string{})
}

fn t_crx() &Mime {
	return node('application/x-chrome-extension', '.crx', crx, []&Mime{}, []string{})
}

fn t_ttf() &Mime {
	return node('font/ttf', '.ttf', ttf, []&Mime{}, ['font/sfnt', 'application/x-font-ttf', 'application/font-sfnt'])
}

fn t_woff() &Mime {
	return node('font/woff', '.woff', woff, []&Mime{}, []string{})
}

fn t_woff2() &Mime {
	return node('font/woff2', '.woff2', woff2, []&Mime{}, []string{})
}

fn t_otf() &Mime {
	return node('font/otf', '.otf', otf, []&Mime{}, []string{})
}

fn t_ttc() &Mime {
	return node('font/collection', '.ttc', ttc, []&Mime{}, []string{})
}

fn t_eot() &Mime {
	return node('application/vnd.ms-fontobject', '.eot', eot, []&Mime{}, []string{})
}

fn t_wasm() &Mime {
	return node('application/wasm', '.wasm', wasm, []&Mime{}, []string{})
}

fn t_shp() &Mime {
	return node('application/vnd.shp', '.shp', shp, []&Mime{}, []string{})
}

fn t_shx() &Mime {
	return node('application/vnd.shx', '.shx', shx, [t_shp()], []string{})
}

fn t_dbf() &Mime {
	return node('application/x-dbf', '.dbf', dbf, []&Mime{}, []string{})
}

fn t_exe() &Mime {
	return node('application/vnd.microsoft.portable-executable', '.exe', exe, []&Mime{}, []string{})
}

fn t_elf() &Mime {
	return node('application/x-elf', '', elf, [t_elf_obj(), t_elf_exe(), t_elf_lib(), t_elf_dump()], []string{})
}

fn t_elf_obj() &Mime {
	return node('application/x-object', '', elf_obj, []&Mime{}, []string{})
}

fn t_elf_exe() &Mime {
	return node('application/x-executable', '', elf_exe, []&Mime{}, []string{})
}

fn t_elf_lib() &Mime {
	return node('application/x-sharedlib', '.so', elf_lib, []&Mime{}, []string{})
}

fn t_elf_dump() &Mime {
	return node('application/x-coredump', '', elf_dump, []&Mime{}, []string{})
}

fn t_ar() &Mime {
	return node('application/x-archive', '.a', ar, [t_deb()], ['application/x-unix-archive'])
}

fn t_deb() &Mime {
	return node('application/vnd.debian.binary-package', '.deb', deb, []&Mime{}, []string{})
}

fn t_rpm() &Mime {
	return node('application/x-rpm', '.rpm', rpm, []&Mime{}, []string{})
}

fn t_dcm() &Mime {
	return node('application/dicom', '.dcm', dcm, []&Mime{}, []string{})
}

fn t_odt() &Mime {
	return node('application/vnd.oasis.opendocument.text', '.odt', odt, [t_ott()], ['application/x-vnd.oasis.opendocument.text'])
}

fn t_ott() &Mime {
	return node('application/vnd.oasis.opendocument.text-template', '.ott', ott, []&Mime{}, ['application/x-vnd.oasis.opendocument.text-template'])
}

fn t_ods() &Mime {
	return node('application/vnd.oasis.opendocument.spreadsheet', '.ods', ods, [t_ots()], ['application/x-vnd.oasis.opendocument.spreadsheet'])
}

fn t_ots() &Mime {
	return node('application/vnd.oasis.opendocument.spreadsheet-template', '.ots', ots, []&Mime{}, ['application/x-vnd.oasis.opendocument.spreadsheet-template'])
}

fn t_odp() &Mime {
	return node('application/vnd.oasis.opendocument.presentation', '.odp', odp, [t_otp()], ['application/x-vnd.oasis.opendocument.presentation'])
}

fn t_otp() &Mime {
	return node('application/vnd.oasis.opendocument.presentation-template', '.otp', otp, []&Mime{}, ['application/x-vnd.oasis.opendocument.presentation-template'])
}

fn t_odg() &Mime {
	return node('application/vnd.oasis.opendocument.graphics', '.odg', odg, [t_otg()], ['application/x-vnd.oasis.opendocument.graphics'])
}

fn t_otg() &Mime {
	return node('application/vnd.oasis.opendocument.graphics-template', '.otg', otg, []&Mime{}, ['application/x-vnd.oasis.opendocument.graphics-template'])
}

fn t_odf() &Mime {
	return node('application/vnd.oasis.opendocument.formula', '.odf', odf, []&Mime{}, ['application/x-vnd.oasis.opendocument.formula'])
}

fn t_odc() &Mime {
	return node('application/vnd.oasis.opendocument.chart', '.odc', odc, []&Mime{}, ['application/x-vnd.oasis.opendocument.chart'])
}

fn t_sxc() &Mime {
	return node('application/vnd.sun.xml.calc', '.sxc', sxc, []&Mime{}, []string{})
}

fn t_rar() &Mime {
	return node('application/vnd.rar', '.rar', rar, []&Mime{}, ['application/x-rar-compressed', 'application/x-rar'])
}

fn t_djvu() &Mime {
	return node('image/vnd.djvu', '.djvu', djvu, []&Mime{}, []string{})
}

fn t_mobi() &Mime {
	return node('application/x-mobipocket-ebook', '.mobi', mobi, []&Mime{}, []string{})
}

fn t_lit() &Mime {
	return node('application/x-ms-reader', '.lit', lit, []&Mime{}, []string{})
}

fn t_sqlite3() &Mime {
	return node('application/vnd.sqlite3', '.sqlite', sqlite, []&Mime{}, ['application/x-sqlite3'])
}

fn t_dwg() &Mime {
	return node('image/vnd.dwg', '.dwg', dwg, []&Mime{}, ['image/x-dwg', 'application/acad', 'application/x-acad', 'application/autocad_dwg', 'application/dwg', 'application/x-dwg', 'application/x-autocad', 'drawing/dwg'])
}

fn t_warc() &Mime {
	return node('application/warc', '.warc', warc, []&Mime{}, []string{})
}

fn t_nes() &Mime {
	return node('application/vnd.nintendo.snes.rom', '.nes', nes, []&Mime{}, []string{})
}

fn t_lnk() &Mime {
	return node('application/x-ms-shortcut', '.lnk', lnk, []&Mime{}, []string{})
}

fn t_macho() &Mime {
	return node('application/x-mach-binary', '.macho', macho, []&Mime{}, []string{})
}

fn t_qcp() &Mime {
	return node('audio/qcelp', '.qcp', qcp, []&Mime{}, []string{})
}

fn t_mrc() &Mime {
	return node('application/marc', '.mrc', marc, []&Mime{}, []string{})
}

fn t_mdb() &Mime {
	return node('application/x-msaccess', '.mdb', ms_access_mdb, []&Mime{}, []string{})
}

fn t_accdb() &Mime {
	return node('application/x-msaccess', '.accdb', ms_access_ace, []&Mime{}, []string{})
}

fn t_zstd() &Mime {
	return node('application/zstd', '.zst', zstd, []&Mime{}, []string{})
}

fn t_cab() &Mime {
	return node('application/vnd.ms-cab-compressed', '.cab', cab, []&Mime{}, []string{})
}

fn t_cab_is() &Mime {
	return node('application/x-installshield', '.cab', install_shield_cab, []&Mime{}, []string{})
}

fn t_lzip() &Mime {
	return node('application/lzip', '.lz', lzip, []&Mime{}, ['application/x-lzip'])
}

fn t_torrent() &Mime {
	return node('application/x-bittorrent', '.torrent', torrent, []&Mime{}, []string{})
}

fn t_cpio() &Mime {
	return node('application/x-cpio', '.cpio', cpio, []&Mime{}, []string{})
}

fn t_tzif() &Mime {
	return node('application/tzif', '', tzif, []&Mime{}, []string{})
}

fn t_p7s() &Mime {
	return node('application/pkcs7-signature', '.p7s', p7s, []&Mime{}, []string{})
}

fn t_xcf() &Mime {
	return node('image/x-xcf', '.xcf', xcf, []&Mime{}, []string{})
}

fn t_pat() &Mime {
	return node('image/x-gimp-pat', '.pat', pat, []&Mime{}, []string{})
}

fn t_gbr() &Mime {
	return node('image/x-gimp-gbr', '.gbr', gbr, []&Mime{}, []string{})
}

fn t_xfdf() &Mime {
	return node('application/vnd.adobe.xfdf', '.xfdf', xfdf, []&Mime{}, []string{})
}

fn t_glb() &Mime {
	return node('model/gltf-binary', '.glb', glb, []&Mime{}, []string{})
}

fn t_gltf() &Mime {
	return node('model/gltf+json', '.gltf', gltf, []&Mime{}, []string{})
}

fn t_jxr() &Mime {
	return node('image/jxr', '.jxr', jxr, []&Mime{}, ['image/vnd.ms-photo'])
}

fn t_parquet() &Mime {
	return node('application/vnd.apache.parquet', '.parquet', par1, []&Mime{}, ['application/x-parquet'])
}

fn t_netpbm() &Mime {
	return node('image/x-portable-bitmap', '.pbm', net_pbm, []&Mime{}, []string{})
}

fn t_netpgm() &Mime {
	return node('image/x-portable-graymap', '.pgm', net_pgm, []&Mime{}, []string{})
}

fn t_netppm() &Mime {
	return node('image/x-portable-pixmap', '.ppm', net_ppm, []&Mime{}, []string{})
}

fn t_netpam() &Mime {
	return node('image/x-portable-arbitrarymap', '.pam', net_pam, []&Mime{}, []string{})
}

fn t_cbor() &Mime {
	return node('application/cbor', '.cbor', cbor, []&Mime{}, []string{})
}

fn t_one_note() &Mime {
	return node('application/onenote', '.one', one_note, []&Mime{}, []string{})
}

fn t_chm() &Mime {
	return node('application/vnd.ms-htmlhelp', '.chm', chm, []&Mime{}, []string{})
}

fn t_wpd() &Mime {
	return node('application/vnd.wordperfect', '.wpd', wpd, []&Mime{}, []string{})
}

fn t_dxf() &Mime {
	return node('image/vnd.dxf', '.dxf', dxf, []&Mime{}, []string{})
}

fn t_rfc822() &Mime {
	return node('message/rfc822', '.eml', rfc822, []&Mime{}, []string{})
}

fn t_grib() &Mime {
	return node('application/grib', '.grb', grib, []&Mime{}, []string{})
}

fn t_zlib() &Mime {
	return node('application/zlib', '', zlib, []&Mime{}, []string{})
}

fn t_inf() &Mime {
	return node('application/x-os2-inf', '.inf', inf, []&Mime{}, []string{})
}

fn t_hlp() &Mime {
	return node('application/x-os2-hlp', '.hlp', hlp, []&Mime{}, []string{})
}

fn t_fm() &Mime {
	return node('application/vnd.framemaker', '.fm', frame_maker, []&Mime{}, []string{})
}

fn t_bufr() &Mime {
	return node('application/bufr', '.bufr', bufr, []&Mime{}, []string{})
}

fn t_gedcom() &Mime {
	return node('text/vnd.familysearch.gedcom', '.ged', gedcom, []&Mime{}, []string{})
}

fn t_pcap() &Mime {
	return node('application/vnd.tcpdump.pcap', '.pcap', pcap, []&Mime{}, []string{})
}
