#!/usr/bin/env python3
"""
Fast HTTP-Range extractor for Honor MagicOS 11 (Android 17) full OTA ZIPs where payload.bin is STORED.
Connects directly (bypassing HTTP_PROXY) with persistent HTTP keep-alive connections and concurrency caps.
Supports op_type 0 (REPLACE), 1 (REPLACE_BZ), 6 (ZERO), 8 (REPLACE_XZ), 14 (REPLACE_ZSTD).
"""
import bz2
import concurrent.futures
import http.client
import lzma
import os
import ssl
import struct
import sys
import threading
import time
from pathlib import Path
from urllib.parse import urlparse

try:
    import zstandard as zstd
except ImportError:
    zstd = None

_tls_ctx = ssl.create_default_context()
_thread_local = threading.local()


class RangeFetcher:
    def __init__(self, url, concurrency=12):
        u = urlparse(url)
        self.scheme = u.scheme
        self.host = u.hostname
        self.port = u.port or (443 if u.scheme == "https" else 80)
        self.path = u.path + (f"?{u.query}" if u.query else "")
        self.sem = threading.Semaphore(concurrency)

    def _make_conn(self, timeout=45):
        if self.scheme == "https":
            return http.client.HTTPSConnection(self.host, self.port, timeout=timeout, context=_tls_ctx)
        return http.client.HTTPConnection(self.host, self.port, timeout=timeout)

    def _get_conn(self):
        c = getattr(_thread_local, "conn", None)
        if c is None:
            c = self._make_conn(timeout=45)
            _thread_local.conn = c
        return c

    def _drop_conn(self):
        c = getattr(_thread_local, "conn", None)
        if c is not None:
            _thread_local.conn = None
            try:
                c.close()
            except Exception:
                pass

    def get_total_size(self):
        c = self._make_conn(timeout=30)
        c.request("GET", self.path, headers={"Range": "bytes=0-63", "User-Agent": "okhttp/4.9.3"})
        r = c.getresponse()
        if r.status not in (200, 206):
            st = r.status
            r.read()
            c.close()
            raise RuntimeError(f"HTTP {st} probing {self.host}{self.path}")
        cr = r.getheader("Content-Range", "")
        r.read()
        c.close()
        return int(cr.split("/")[-1])

    def fetch_range(self, start, end, retries=12):
        expected = end - start + 1
        last_err = None
        for attempt in range(retries):
            try:
                with self.sem:
                    c = self._get_conn()
                    c.request(
                        "GET",
                        self.path,
                        headers={
                            "Range": f"bytes={start}-{end}",
                            "User-Agent": "okhttp/4.9.3",
                            "Connection": "keep-alive",
                        },
                    )
                    r = c.getresponse()
                    if r.status not in (200, 206):
                        status = r.status
                        r.read()
                        self._drop_conn()
                        raise RuntimeError(f"HTTP {status} from {self.host}")
                    chunks = []
                    got = 0
                    while got < expected:
                        buf = r.read(min(1048576, expected - got))
                        if not buf:
                            break
                        chunks.append(buf)
                        got += len(buf)
                    if got == expected:
                        return b"".join(chunks)
                    self._drop_conn()
                    raise RuntimeError(f"Short read {got}/{expected}")
            except Exception as e:
                last_err = e
                self._drop_conn()
                time.sleep(min(6.0, 0.4 * (attempt + 1)))
        raise RuntimeError(f"Range {start}-{end} failed after {retries} retries: {last_err}")


def read_varint(buf, i):
    res, shift = 0, 0
    while True:
        b = buf[i]
        i += 1
        res |= (b & 0x7F) << shift
        if not (b & 0x80):
            return res, i
        shift += 7


def iter_fields(buf):
    i = 0
    n = len(buf)
    while i < n:
        tag, i = read_varint(buf, i)
        fnum, wtype = tag >> 3, tag & 7
        if wtype == 0:
            val, i = read_varint(buf, i)
        elif wtype == 2:
            ln, i = read_varint(buf, i)
            val = buf[i:i + ln]
            i += ln
        elif wtype == 1:
            val = buf[i:i + 8]
            i += 8
        elif wtype == 5:
            val = buf[i:i + 4]
            i += 4
        else:
            raise ValueError(f"Unsupported protobuf wire type {wtype}")
        yield fnum, wtype, val


def find_payload_offset(fetcher):
    head = fetcher.fetch_range(0, 8191)
    idx = head.find(b"CrAU")
    if idx != -1:
        return idx
    total = fetcher.get_total_size()
    tail = fetcher.fetch_range(max(0, total - 65536), total - 1)
    eocd = tail.rfind(b"PK\x05\x06")
    assert eocd != -1, "ZIP EOCD not found"
    loc = tail.rfind(b"PK\x06\x07", 0, eocd)
    if loc != -1:
        z64_off = struct.unpack_from("<Q", tail, loc + 8)[0]
        z64 = fetcher.fetch_range(z64_off, z64_off + 55)
        cd_size, cd_off = struct.unpack_from("<QQ", z64, 40)
    else:
        cd_size, cd_off = struct.unpack_from("<II", tail, eocd + 12)
    cd = fetcher.fetch_range(cd_off, cd_off + cd_size - 1)
    pos = 0
    while pos < len(cd):
        assert cd[pos:pos + 4] == b"PK\x01\x02"
        fn_len, ex_len, cm_len = struct.unpack_from("<HHH", cd, pos + 28)
        lh_off = struct.unpack_from("<I", cd, pos + 42)[0]
        fn = cd[pos + 46:pos + 46 + fn_len].decode("utf-8", "replace")
        if fn == "payload.bin":
            extra = cd[pos + 46 + fn_len:pos + 46 + fn_len + ex_len]
            ep = 0
            while ep + 4 <= len(extra):
                eid, esz = struct.unpack_from("<HH", extra, ep)
                if eid == 0x0001 and lh_off == 0xFFFFFFFF:
                    lh_off = struct.unpack_from("<Q", extra, ep + 4 + esz - 8)[0]
                ep += 4 + esz
            lh = fetcher.fetch_range(lh_off, lh_off + 255)
            lfn, lex = struct.unpack_from("<HH", lh, 26)
            return lh_off + 30 + lfn + lex
        pos += 46 + fn_len + ex_len + cm_len
    raise RuntimeError("payload.bin not found in ZIP")


def parse_manifest(fetcher, p_start):
    ph = fetcher.fetch_range(p_start, p_start + 23)
    assert ph[:4] == b"CrAU", f"Bad CrAU magic: {ph[:4]!r}"
    ver, manifest_len, meta_sig_len = struct.unpack_from(">QQI", ph, 4)
    manifest_bytes = fetcher.fetch_range(p_start + 24, p_start + 24 + manifest_len - 1)
    data_blob_start = p_start + 24 + manifest_len + meta_sig_len

    block_size = 4096
    partitions = {}
    for fnum, wtype, val in iter_fields(manifest_bytes):
        if fnum == 3 and wtype == 0:
            block_size = val
        elif fnum == 13 and wtype == 2:
            pname, new_sz, ops = "", 0, []
            for pf, pw, pv in iter_fields(val):
                if pf == 1 and pw == 2:
                    pname = pv.decode("utf-8", "replace")
                elif pf == 7 and pw == 2:
                    for ifn, iw, iv in iter_fields(pv):
                        if ifn == 1 and iw == 0:
                            new_sz = iv
                elif pf in (2, 8) and pw == 2:
                    op_type, data_off, data_len, dst_exts = 0, 0, 0, []
                    for of, ow, ov in iter_fields(pv):
                        if of == 1 and ow == 0:
                            op_type = ov
                        elif of == 2 and ow == 0:
                            data_off = ov
                        elif of == 3 and ow == 0:
                            data_len = ov
                        elif of == 6 and ow == 2:
                            sb, nb = 0, 0
                            for ef, ew, ev in iter_fields(ov):
                                if ef == 1 and ew == 0:
                                    sb = ev
                                elif ef == 2 and ew == 0:
                                    nb = ev
                            dst_exts.append((sb, nb))
                    ops.append((op_type, data_off, data_len, dst_exts))
            partitions[pname] = (new_sz, ops)
    return block_size, data_blob_start, partitions


def decompress_op(op_type, raw):
    if op_type == 0:
        return raw
    if op_type == 1:
        return bz2.decompress(raw)
    if op_type == 8:
        return lzma.decompress(raw)
    if op_type == 14:
        if zstd is None:
            raise RuntimeError("zstandard module required for REPLACE_ZSTD")
        return zstd.ZstdDecompressor().decompress(raw)
    raise ValueError(f"Unsupported op_type={op_type}")


def extract_partition(fetcher, block_size, data_blob_start, pname, pinfo, out_dir):
    new_sz, ops = pinfo
    out_path = Path(out_dir) / f"{pname}.img"
    t0 = time.time()
    print(f"[EXTRACT] {pname}: {new_sz/1024/1024:.1f} MiB, {len(ops)} ops -> {out_path}", flush=True)

    # Batch contiguous non-zero operations into ~4 MiB HTTP range requests for high throughput
    nonzero_ops = [op for op in ops if op[0] != 6 and op[2] > 0]
    nonzero_ops.sort(key=lambda x: x[1])

    batches = []
    cur = []
    cur_start = None
    cur_end = None
    MAX_BATCH = 4 * 1024 * 1024
    MAX_GAP = 128 * 1024
    for op in nonzero_ops:
        op_type, d_off, d_len, dst_exts = op
        s = data_blob_start + d_off
        e = s + d_len - 1
        if cur and (s - cur_end <= MAX_GAP) and (e - cur_start + 1 <= MAX_BATCH):
            cur.append(op)
            if e > cur_end:
                cur_end = e
        else:
            if cur:
                batches.append((cur_start, cur_end, cur))
            cur = [op]
            cur_start, cur_end = s, e
    if cur:
        batches.append((cur_start, cur_end, cur))

    out_f = open(str(out_path), "wb")
    out_f.truncate(new_sz)

    done_bytes = [0]
    lock = threading.Lock()
    write_lock = threading.Lock()
    total_dl = sum(e - s + 1 for s, e, _ in batches)

    def run_batch(batch):
        b_start, b_end, b_ops = batch
        blob = fetcher.fetch_range(b_start, b_end)
        for op_type, d_off, d_len, dst_exts in b_ops:
            rel = (data_blob_start + d_off) - b_start
            raw = blob[rel:rel + d_len]
            dec = decompress_op(op_type, raw)
            pos = 0
            for sb, nb in dst_exts:
                nbytes = nb * block_size
                chunk = dec[pos:pos + nbytes]
                if len(chunk) < nbytes:
                    chunk += b"\x00" * (nbytes - len(chunk))
                with write_lock:
                    out_f.seek(sb * block_size)
                    out_f.write(chunk)
                pos += nbytes
        with lock:
            done_bytes[0] += (b_end - b_start + 1)

    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=12) as ex:
            futs = [ex.submit(run_batch, b) for b in batches]
            last_log = time.time()
            for idx, f in enumerate(concurrent.futures.as_completed(futs), 1):
                f.result()
                now = time.time()
                if now - last_log >= 5.0 or idx == len(futs):
                    pct = (done_bytes[0] * 100.0 / total_dl) if total_dl else 100.0
                    spd = (done_bytes[0] / 1024 / 1024) / max(0.01, now - t0)
                    print(f"  [{pname}] {pct:5.1f}% ({done_bytes[0]/1024/1024:.1f}/{total_dl/1024/1024:.1f} MiB, {spd:.1f} MiB/s)", flush=True)
                    last_log = now
    finally:
        out_f.close()
    print(f"[DONE] {pname}.img ({new_sz/1024/1024:.1f} MiB) in {time.time()-t0:.1f}s", flush=True)


def main():
    if len(sys.argv) < 4:
        print("Usage: extract_honor_payload.py <ota_zip_url> <out_dir> <part1> [part2 ...]", file=sys.stderr)
        sys.exit(1)
    url = sys.argv[1]
    out_dir = sys.argv[2]
    wanted = sys.argv[3:]
    Path(out_dir).mkdir(parents=True, exist_ok=True)
    fetcher = RangeFetcher(url, concurrency=12)
    p_start = find_payload_offset(fetcher)
    block_size, data_blob_start, partitions = parse_manifest(fetcher, p_start)
    print(f"[INFO] payload_offset={p_start}, block_size={block_size}, partitions={len(partitions)}", flush=True)
    for w in wanted:
        if w not in partitions:
            print(f"[WARN] Partition '{w}' not in payload, skipping", flush=True)
            continue
        extract_partition(fetcher, block_size, data_blob_start, w, partitions[w], out_dir)


if __name__ == "__main__":
    main()
