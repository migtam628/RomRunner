/* Disc images: .cue with one or more .bin files, a lone .bin/.img, and
 * .iso (2048-byte sectors). Every sector is handed out in raw form (2352
 * bytes), built around the data when the image only stores part of it. */
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ps1.h"

#define MAX_FILES 99

typedef struct {
  bool audio;
  int sector_size;       /* bytes per sector in the image: 2352, 2336 or 2048 */
  int file;
  int32_t first;         /* first sector in the file belonging to the track (index 0 or 1) */
  int32_t start;         /* index 1, disc sector (0 = 00:02:00) */
  int32_t delta;         /* disc sector = file sector + delta */
  int64_t offset;        /* byte offset of file sector `first` */
} DiscTrack;

struct Disc {
  FILE *files[MAX_FILES];
  int num_files, num_tracks;
  DiscTrack tracks[100];
  int32_t end;           /* lead-out */
  char region;           /* 'A' America, 'E' Europe, 'I' Japan */
};

static int64_t file_size(FILE *f) {
  if (fseek(f, 0, SEEK_END)) return -1;
  return (int64_t)ftell(f);
}

static uint8_t bcd(int v) { return (uint8_t)((v / 10) << 4 | v % 10); }

static bool ends_with(const char *s, const char *ext) {
  size_t n = strlen(s), m = strlen(ext);
  if (n < m) return false;
  for (size_t i = 0; i < m; i++)
    if (tolower((unsigned char)s[n - m + i]) != ext[i]) return false;
  return true;
}

/* The next word of a cue line, honouring quotes. */
static bool word(const char **s, char *out, size_t max) {
  while (isspace((unsigned char)**s)) (*s)++;
  if (!**s) return false;
  char stop = 0;
  if (**s == '"') { stop = '"'; (*s)++; }
  size_t n = 0;
  while (**s && (stop ? **s != stop : !isspace((unsigned char)**s))) {
    if (n + 1 < max) out[n++] = **s;
    (*s)++;
  }
  if (stop && **s) (*s)++;
  out[n] = 0;
  return true;
}

static bool msf(const char *t, int32_t *v) {
  int m, s, f;
  if (sscanf(t, "%d:%d:%d", &m, &s, &f) != 3 || m < 0 || s < 0 || f < 0) return false;
  *v = (m * 60 + s) * 75 + f;
  return true;
}

static bool open_cue(Disc *d, const char *path) {
  FILE *cue = fopen(path, "rb");
  if (!cue) return false;
  char dir[1024];
  snprintf(dir, sizeof dir, "%s", path);
  char *slash = strrchr(dir, '/'), *back = strrchr(dir, '\\');
  if (back > slash) slash = back;
  if (slash) slash[1] = 0; else dir[0] = 0;

  char line[1024], w[768];
  int32_t file_base = 0;     /* disc sector where the current file begins */
  int32_t gap = 0;           /* PREGAPs so far that aren't stored in the file */
  int32_t file_sectors = 0;
  int file_first = 0;        /* first track of the current file */
  bool ok = true;
  DiscTrack *t = NULL;
  int32_t idx0 = -1;
  while (ok && fgets(line, sizeof line, cue)) {
    const char *s = line;
    if (!strncmp(s, "\xEF\xBB\xBF", 3)) s += 3;
    if (!word(&s, w, sizeof w)) continue;
    for (char *c = w; *c; c++) *c = (char)toupper((unsigned char)*c);
    if (!strcmp(w, "FILE")) {
      if (d->num_files) file_base += file_sectors + gap;
      gap = 0;
      if (!word(&s, w, sizeof w) || d->num_files == MAX_FILES) { ok = false; break; }
      const char *name = strrchr(w, '/') ? strrchr(w, '/') + 1 : w;
      if (strrchr(name, '\\')) name = strrchr(name, '\\') + 1;
      char full[2048];
      snprintf(full, sizeof full, "%s%s", dir, name);
      FILE *f = fopen(full, "rb");
      if (!f) { ok = false; break; }
      d->files[d->num_files++] = f;
      file_first = d->num_tracks;
      file_sectors = (int32_t)(file_size(f) / 2352);
    } else if (!strcmp(w, "TRACK")) {
      if (!d->num_files || d->num_tracks == 99 || !word(&s, w, sizeof w) || !word(&s, w, sizeof w)) { ok = false; break; }
      t = &d->tracks[d->num_tracks++];
      memset(t, 0, sizeof *t);
      t->audio = !strcmp(w, "AUDIO");
      t->sector_size = strstr(w, "2048") ? 2048 : strstr(w, "2336") ? 2336 : 2352;
      t->file = d->num_files - 1;
      idx0 = -1;
      if (d->num_tracks - 1 == file_first) file_sectors = (int32_t)(file_size(d->files[t->file]) / t->sector_size);
    } else if (!strcmp(w, "PREGAP") && t) {
      int32_t v;
      if (word(&s, w, sizeof w) && msf(w, &v)) gap += v;
    } else if (!strcmp(w, "INDEX") && t) {
      char at[32];
      int32_t v;
      if (!word(&s, w, sizeof w) || !word(&s, at, sizeof at) || !msf(at, &v)) { ok = false; break; }
      int n = atoi(w);
      if (n == 0) idx0 = v;
      else if (n == 1) {
        t->first = idx0 >= 0 ? idx0 : v;
        t->delta = file_base + gap;
        t->start = v + t->delta;
        t->offset = (int64_t)t->first * t->sector_size;
        /* Tracks of different sector sizes in one file. */
        if (d->num_tracks - 1 > file_first) {
          DiscTrack *prev = t - 1;
          t->offset = prev->offset + (int64_t)(t->first - prev->first) * prev->sector_size;
        }
      }
    }
  }
  fclose(cue);
  if (!ok || !d->num_tracks) return false;
  d->end = file_base + file_sectors + gap;
  return true;
}

static bool open_single(Disc *d, const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f) return false;
  d->files[0] = f;
  d->num_files = 1;
  uint8_t head[16] = {0};
  if (fread(head, 1, 16, f) != 16) return false;
  static const uint8_t sync[12] = {0, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 0};
  int64_t size = file_size(f);
  DiscTrack *t = &d->tracks[d->num_tracks++];
  t->sector_size = !memcmp(head, sync, 12) ? 2352 : 2048;
  if (t->sector_size == 2048) {   /* must look like an ISO 9660 volume */
    char id[5];
    if (fseek(f, 16 * 2048 + 1, SEEK_SET) || fread(id, 1, 5, f) != 5 || memcmp(id, "CD001", 5)) return false;
  }
  d->end = (int32_t)(size / t->sector_size);
  return d->end > 16;
}

void disc_close(Disc *d) {
  if (!d) return;
  for (int i = 0; i < d->num_files; i++) fclose(d->files[i]);
  free(d);
}

Disc *disc_open(const char *path) {
  Disc *d = (Disc *)calloc(1, sizeof *d);
  if (!d) return NULL;
  if (!(ends_with(path, ".cue") ? open_cue(d, path) : open_single(d, path))) {
    disc_close(d);
    return NULL;
  }
  /* The licence text in sector 4 names the region the disc was made for. */
  uint8_t raw[2352];
  d->region = 'A';
  disc_read(d, 4, raw);
  for (int i = 24; i < 24 + 200; i++) {
    if (!memcmp(raw + i, "Euro", 4)) d->region = 'E';
    if (!memcmp(raw + i, "Inc.", 4)) d->region = 'I';
    if (!memcmp(raw + i, "Amer", 4)) d->region = 'A';
  }
  return d;
}

char disc_region(const Disc *d) { return d->region; }
int disc_tracks(const Disc *d) { return d->num_tracks; }
int32_t disc_end(const Disc *d) { return d->end; }
int32_t disc_track_start(const Disc *d, int track) {
  if (track < 1) return d->end;
  return track <= d->num_tracks ? d->tracks[track - 1].start : d->end;
}
bool disc_track_audio(const Disc *d, int track) { return track >= 1 && track <= d->num_tracks && d->tracks[track - 1].audio; }

/* Track that a sector belongs to (its pregap counts as the track's). */
int disc_track_at(const Disc *d, int32_t lba) {
  if (lba >= d->end) return 0xAA;
  for (int i = d->num_tracks; i > 1; i--) {
    const DiscTrack *t = &d->tracks[i - 1], *prev = t - 1;
    int32_t from = t->first + t->delta;
    if (from > t->start) from = t->start;
    (void)prev;
    if (lba >= from) return i;
  }
  return 1;
}

bool disc_read(Disc *d, int32_t lba, uint8_t raw[2352]) {
  memset(raw, 0, 2352);
  int n = lba < 0 ? 1 : disc_track_at(d, lba);
  bool data = !disc_track_audio(d, n);
  if (data) {
    int32_t a = lba + 150;
    memset(raw + 1, 0xFF, 10);
    raw[12] = bcd(a / 4500); raw[13] = bcd(a / 75 % 60); raw[14] = bcd(a % 75); raw[15] = 2;
  }
  if (lba < 0 || n == 0xAA) return false;
  const DiscTrack *t = &d->tracks[n - 1];
  int32_t rel = lba - t->delta - t->first;
  if (rel < 0) return true;   /* a gap the image doesn't store: silence */
  uint8_t *dst = raw;
  if (t->sector_size == 2336) dst = raw + 16;
  if (t->sector_size == 2048) {
    dst = raw + 24;
    raw[18] = raw[22] = 0x08;   /* subheader: data, form 1 */
  }
  FILE *f = d->files[t->file];
  if (fseek(f, (long)(t->offset + (int64_t)rel * t->sector_size), SEEK_SET)) return false;
  return fread(dst, 1, (size_t)t->sector_size, f) == (size_t)t->sector_size;
}
