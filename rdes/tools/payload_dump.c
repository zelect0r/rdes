/* Minimal Android OTA payload.bin inspector/extractor for rdes.
 *
 * Reads the 24-byte CrAU header and the protobuf DeltaArchiveManifest directly,
 * so no Python/protobuf runtime is needed on the device. Supports full-payload
 * REPLACE, REPLACE_BZ and REPLACE_XZ operations (the types crDroid ships).
 *
 * Usage:
 *   payload_dump list <payload.bin>
 *   payload_dump dump <payload.bin> <outdir> <name,name,...|*>
 */
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include <bzlib.h>
#include <lzma.h>

#define MAX_MANIFEST (16u * 1024u * 1024u)
#define CHUNK (64u * 1024u)
#define MAX_NAME 64

typedef struct {
  const uint8_t *p;
  size_t n;
  size_t i;
} Buf;

typedef struct {
  char name[MAX_NAME];
  uint8_t hash[32];
  int has_hash;
  const uint8_t *msg;
  size_t msglen;
} Part;

static void die(const char *msg) {
  fprintf(stderr, "ERROR=%s\n", msg);
  exit(1);
}

static uint64_t be64(const uint8_t *p) {
  uint64_t v = 0;
  for (int i = 0; i < 8; i++) v = (v << 8) | p[i];
  return v;
}

static uint32_t be32(const uint8_t *p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
         ((uint32_t)p[2] << 8) | p[3];
}

static int varint(Buf *b, uint64_t *out) {
  uint64_t v = 0;
  unsigned shift = 0;
  while (b->i < b->n && shift < 64) {
    uint8_t c = b->p[b->i++];
    v |= (uint64_t)(c & 0x7f) << shift;
    if (!(c & 0x80)) { *out = v; return 1; }
    shift += 7;
  }
  return 0;
}

/* Returns 0 at end, 1 on a field, -1 on malformed input. */
static int field(Buf *b, uint32_t *num, uint32_t *wire, Buf *val, uint64_t *scalar) {
  uint64_t key;
  if (b->i >= b->n) return 0;
  if (!varint(b, &key)) return -1;
  *num = (uint32_t)(key >> 3);
  *wire = (uint32_t)(key & 7);
  if (*num == 0) return -1;
  if (*wire == 0) {
    if (!varint(b, scalar)) return -1;
    val->p = NULL; val->n = 0;
  } else if (*wire == 2) {
    uint64_t len;
    if (!varint(b, &len) || len > b->n - b->i) return -1;
    val->p = b->p + b->i;
    val->n = (size_t)len;
    b->i += (size_t)len;
    *scalar = 0;
  } else if (*wire == 1) {
    if (b->n - b->i < 8) return -1;
    val->p = b->p + b->i; val->n = 8; b->i += 8; *scalar = 0;
  } else if (*wire == 5) {
    if (b->n - b->i < 4) return -1;
    val->p = b->p + b->i; val->n = 4; b->i += 4; *scalar = 0;
  } else {
    return -1;
  }
  return 1;
}

static void hex(const uint8_t *p, size_t n, char *out) {
  static const char *d = "0123456789abcdef";
  for (size_t i = 0; i < n; i++) {
    out[i * 2] = d[p[i] >> 4];
    out[i * 2 + 1] = d[p[i] & 15];
  }
  out[n * 2] = 0;
}

static int safe_name(const char *s) {
  if (!s || !*s || strlen(s) >= MAX_NAME) return 0;
  for (const char *p = s; *p; p++)
    if (!(isalnum((unsigned char)*p) || *p == '_' || *p == '-')) return 0;
  return 1;
}

static Part *read_parts(const uint8_t *manifest, size_t mlen,
                        uint64_t *block_size, size_t *count) {
  Buf m = { manifest, mlen, 0 };
  Part *parts = calloc(512, sizeof(Part));
  if (!parts) die("out of memory");
  *count = 0;
  *block_size = 4096;
  while (m.i < m.n) {
    uint32_t f, w; uint64_t s; Buf v;
    int r = field(&m, &f, &w, &v, &s);
    if (r == 0) break;
    if (r < 0) die("bad manifest");
    if (f == 3 && w == 0) *block_size = s ? s : 4096;
    if (f != 13 || w != 2) continue;              /* partitions */
    if (*count >= 512) die("too many partitions");
    Part *p = &parts[*count];
    p->msg = v.p; p->msglen = v.n;
    Buf pb = { v.p, v.n, 0 };
    while (pb.i < pb.n) {
      uint32_t pf, pw; uint64_t ps; Buf pv;
      int pr = field(&pb, &pf, &pw, &pv, &ps);
      if (pr <= 0) break;
      if (pf == 1 && pw == 2 && pv.n < MAX_NAME) {   /* partition_name */
        memcpy(p->name, pv.p, pv.n);
        p->name[pv.n] = 0;
      }
      if (pf == 7 && pw == 2) {                     /* new_partition_info */
        Buf nb = { pv.p, pv.n, 0 };
        while (nb.i < nb.n) {
          uint32_t nf, nw; uint64_t ns; Buf nv;
          int nr = field(&nb, &nf, &nw, &nv, &ns);
          if (nr <= 0) break;
          if (nf == 2 && nw == 2 && nv.n == 32) {
            memcpy(p->hash, nv.p, 32);
            p->has_hash = 1;
          }
        }
      }
    }
    if (safe_name(p->name)) (*count)++;
  }
  return parts;
}

typedef struct { uint64_t start, blocks; } Extent;

static uint64_t extent_total(Extent *e, size_t n, uint64_t bs) {
  uint64_t t = 0;
  for (size_t i = 0; i < n; i++) t += e[i].blocks * bs;
  return t;
}

static uint64_t written_total = 0;

/* Keeps the write position across all decompressor chunks of one operation. */
typedef struct {
  int fd;
  Extent *ext;
  size_t next;
  size_t ei;
  uint64_t bs;
  uint64_t pos;
  uint64_t left;
} WC;

static void wc_init(WC *wc, int fd, Extent *ext, size_t next, uint64_t bs) {
  if (!next) die("operation without dst extents");
  wc->fd = fd; wc->ext = ext; wc->next = next; wc->ei = 0; wc->bs = bs;
  wc->pos = ext[0].start * bs;
  wc->left = ext[0].blocks * bs;
}

static void write_extents(WC *wc, const uint8_t *buf, size_t len) {
  size_t off = 0;
  while (off < len) {
    if (!wc->left) {
      if (++wc->ei >= wc->next) die("decompressed data exceeds partition extents");
      wc->pos = wc->ext[wc->ei].start * wc->bs;
      wc->left = wc->ext[wc->ei].blocks * wc->bs;
    }
    size_t n = len - off;
    if ((uint64_t)n > wc->left) n = (size_t)wc->left;
    uint64_t done = 0;
    while (done < n) {
      ssize_t w = pwrite(wc->fd, buf + off + done, n - (size_t)done,
                         wc->pos + done);
      if (w <= 0) die("write failed");
      done += (uint64_t)w;
    }
    wc->pos += n; wc->left -= n; off += n; written_total += n;
  }
}

/* Protobuf InstallOperation: type=1, data_offset=2, data_length=3,
 * src_extents=4, src_length=5, dst_extents=6, dst_length=7,
 * data_sha256=8. This only handles full (non-delta) payloads. */
static int op_fields(Buf ob, uint64_t *type, uint64_t *off, uint64_t *dlen,
                     Extent *ext, size_t *next) {
  *type = 0; *off = 0; *dlen = 0; *next = 0;
  while (ob.i < ob.n) {
    uint32_t f, w; uint64_t s; Buf v;
    int r = field(&ob, &f, &w, &v, &s);
    if (r == 0) break;
    if (r < 0) die("bad operation");
    if (f == 1 && w == 0) *type = s;
    else if (f == 2 && w == 0) *off = s;
    else if (f == 3 && w == 0) *dlen = s;
    else if (f == 6 && w == 2) {                 /* dst_extents */
      if (*next >= 256) die("too many extents");
      Buf eb = { v.p, v.n, 0 };
      Extent e = {0, 0};
      while (eb.i < eb.n) {
        uint32_t ef, ew; uint64_t es; Buf ev;
        int er = field(&eb, &ef, &ew, &ev, &es);
        if (er <= 0) break;
        if (ef == 1 && ew == 0) e.start = es;
        if (ef == 2 && ew == 0) e.blocks = es;
      }
      if (e.blocks) ext[(*next)++] = e;
    }
  }
  return *type == 0 || *type == 1 || *type == 8 || *type == 6;
}

static uint64_t scan_image_size(Buf pb, uint64_t bs) {
  uint64_t size = 0;
  while (pb.i < pb.n) {
    uint32_t f, w; uint64_t s; Buf v;
    int r = field(&pb, &f, &w, &v, &s);
    if (r == 0) break;
    if (r < 0 || f != 8 || w != 2) continue;
    uint64_t type, off, dlen; Extent ext[256]; size_t next;
    if (!op_fields((Buf){v.p, v.n, 0}, &type, &off, &dlen, ext, &next))
      die("delta/compressed-delta payload is not supported");
    if (!next) die("operation without dst extents");
    for (size_t i = 0; i < next; i++) {
      uint64_t end = (ext[i].start + ext[i].blocks) * bs;
      if (end > size) size = end;
    }
  }
  if (!size) die("empty partition");
  return size;
}

static void decompress_xz(int pfd, uint64_t src, uint64_t len,
                          WC *wc) {
  lzma_stream s = LZMA_STREAM_INIT;
  if (lzma_stream_decoder(&s, UINT64_MAX, LZMA_CONCATENATED) != LZMA_OK)
    die("xz init failed");
  uint8_t in[CHUNK], out[CHUNK];
  uint64_t pos = 0;
  for (;;) {
    if (s.avail_in == 0 && pos < len) {
      size_t want = len - pos > CHUNK ? CHUNK : (size_t)(len - pos);
      if (pread(pfd, in, want, src + pos) != (ssize_t)want) die("short payload read");
      s.next_in = in; s.avail_in = want; pos += want;
    }
    int finish = pos == len && s.avail_in == 0;
    s.next_out = out; s.avail_out = CHUNK;
    lzma_ret r = lzma_code(&s, finish ? LZMA_FINISH : LZMA_RUN);
    size_t got = CHUNK - s.avail_out;
    if (got) write_extents(wc, out, got);
    if (r == LZMA_STREAM_END) break;
    if (r != LZMA_OK) die("xz decode failed");
    if (finish && got == 0) die("truncated xz stream");
  }
  lzma_end(&s);
}

static void decompress_bz2(int pfd, uint64_t src, uint64_t len,
                           WC *wc) {
  bz_stream s;
  memset(&s, 0, sizeof(s));
  if (BZ2_bzDecompressInit(&s, 0, 0) != BZ_OK) die("bzip2 init failed");
  uint8_t in[CHUNK], out[CHUNK];
  uint64_t pos = 0;
  for (;;) {
    if (s.avail_in == 0 && pos < len) {
      size_t want = len - pos > CHUNK ? CHUNK : (size_t)(len - pos);
      if (pread(pfd, in, want, src + pos) != (ssize_t)want) die("short payload read");
      s.next_in = (char *)in; s.avail_in = (unsigned int)want; pos += want;
    }
    s.next_out = (char *)out; s.avail_out = CHUNK;
    int r = BZ2_bzDecompress(&s);
    size_t got = CHUNK - s.avail_out;
    if (got) write_extents(wc, out, got);
    if (r == BZ_STREAM_END) break;
    if (r != BZ_OK) die("bzip2 decode failed");
    if (pos == len && s.avail_in == 0) die("truncated bzip2 stream");
  }
  BZ2_bzDecompressEnd(&s);
}

static void copy_raw(int pfd, uint64_t src, uint64_t len, WC *wc) {
  uint8_t buf[CHUNK];
  uint64_t pos = 0;
  while (pos < len) {
    size_t want = len - pos > CHUNK ? CHUNK : (size_t)(len - pos);
    if (pread(pfd, buf, want, src + pos) != (ssize_t)want) die("short payload read");
    write_extents(wc, buf, want);
    pos += want;
  }
}

static void zero_extents(WC *wc, uint64_t len) {
  static const uint8_t zeros[CHUNK] = {0};
  uint64_t pos = 0;
  while (pos < len) {
    size_t n = len - pos > CHUNK ? CHUNK : (size_t)(len - pos);
    write_extents(wc, zeros, n);
    pos += n;
  }
}

static void dump_part(int pfd, uint64_t data_start, const Part *p,
                      uint64_t bs, const char *outdir) {
  char path[512];
  snprintf(path, sizeof(path), "%s/%s.img", outdir, p->name);
  Buf pb = { p->msg, p->msglen, 0 };
  uint64_t image_size = scan_image_size(pb, bs);
  int fd = open(path, O_CREAT | O_TRUNC | O_RDWR, 0644);
  if (fd < 0) die("cannot create output image");
  if (ftruncate(fd, (off_t)image_size) != 0) die("cannot size output image");
  fprintf(stderr, "IMAGE_SIZE=%s:%llu\n", p->name, (unsigned long long)image_size);

  uint64_t part_written = 0, part_want = 0, last_report = 0;
  pb.i = 0;
  while (pb.i < pb.n) {
    uint32_t f, w; uint64_t s; Buf v;
    int r = field(&pb, &f, &w, &v, &s);
    if (r == 0) break;
    if (r < 0) die("bad partition entry");
    if (f != 8 || w != 2) continue;                 /* operations */
    uint64_t type, off, dlen;
    Extent ext[256];
    size_t next;
    if (!op_fields((Buf){v.p, v.n, 0}, &type, &off, &dlen, ext, &next))
      die("delta/compressed-delta payload is not supported");
    uint64_t want = extent_total(ext, next, bs);
    part_want += want;
    WC wc;
    wc_init(&wc, fd, ext, next, bs);
    written_total = 0;
    if (type == 0) copy_raw(pfd, data_start + off, dlen, &wc);
    else if (type == 1 || type == 4) decompress_bz2(pfd, data_start + off, dlen, &wc);
    else if (type == 8) decompress_xz(pfd, data_start + off, dlen, &wc);
    else if (type == 6) zero_extents(&wc, want);
    else die("unsupported payload operation type");
    if (written_total != want) die("decompressed size mismatch");
    part_written += written_total;
    if (part_want > 0 && part_written - last_report >= (1ULL << 20)) {
      unsigned pct = (unsigned)(part_written * 100 / part_want);
      if (pct > 100) pct = 100;
      fprintf(stderr, "PCT=%s:%u\n", p->name, pct);
      last_report = part_written;
    }
  }
  if (part_want > 0)
    fprintf(stderr, "PCT=%s:%u\n", p->name, 100);
  close(fd);
  char hexhash[65];
  if (p->has_hash) {
    hex(p->hash, 32, hexhash);
    printf("EXPECTED=%s:%s\n", p->name, hexhash);
  }
  struct stat st;
  if (fstat(open(path, O_RDONLY), &st) == 0)
    printf("SIZE=%s:%lld\n", p->name, (long long)st.st_size);
  printf("OK=%s\n", p->name);
}

static int wanted(const Part *p, const char *sel) {
  if (!strcmp(sel, "*")) return 1;
  size_t n = strlen(p->name);
  const char *s = sel;
  while (s && *s) {
    const char *c = strchr(s, ',');
    size_t len = c ? (size_t)(c - s) : strlen(s);
    if (len == n && !strncmp(s, p->name, n)) return 1;
    if (!c) break;
    s = c + 1;
  }
  return 0;
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: payload_dump list|dump <payload.bin> [outdir selection]\n");
    return 2;
  }
  const char *cmd = argv[1], *path = argv[2];
  int pfd = open(path, O_RDONLY);
  if (pfd < 0) die("cannot open payload.bin");
  uint8_t hdr[24];
  if (pread(pfd, hdr, 24, 0) != 24 || memcmp(hdr, "CrAU", 4)) die("not a CrAU payload");
  uint64_t version = be64(hdr + 4);
  uint64_t mlen = be64(hdr + 12);
  uint32_t siglen = be32(hdr + 20);
  if (version != 2) die("unsupported payload version");
  if (!mlen || mlen > MAX_MANIFEST) die("bad manifest size");
  uint8_t *manifest = malloc((size_t)mlen);
  if (!manifest) die("out of memory");
  if (pread(pfd, manifest, (size_t)mlen, 24) != (ssize_t)mlen) die("short manifest");
  uint64_t bs = 4096;
  size_t count = 0;
  Part *parts = read_parts(manifest, (size_t)mlen, &bs, &count);
  uint64_t data_start = 24 + mlen + siglen;

  if (!strcmp(cmd, "list")) {
    printf("PARTITIONS=%zu\n", count);
    for (size_t i = 0; i < count; i++) {
      printf("PARTITION=%s\n", parts[i].name);
      if (parts[i].has_hash) {
        char h[65]; hex(parts[i].hash, 32, h);
        printf("EXPECTED=%s:%s\n", parts[i].name, h);
      }
    }
    return 0;
  }
  if (!strcmp(cmd, "dump")) {
    if (argc != 5) die("dump needs outdir and selection");
    const char *outdir = argv[3], *sel = argv[4];
    if (mkdir(outdir, 0755) != 0 && errno != EEXIST) die("cannot create output dir");
    size_t dumped = 0;
    for (size_t i = 0; i < count; i++) {
      if (!wanted(&parts[i], sel)) continue;
      dump_part(pfd, data_start, &parts[i], bs, outdir);
      dumped++;
    }
    if (!dumped) die("no matching partition");
    printf("DUMPED=%zu\n", dumped);
    return 0;
  }
  die("unknown command");
  return 1;
}
