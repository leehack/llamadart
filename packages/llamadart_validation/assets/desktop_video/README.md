# Desktop video fixture

`v2/red-green.mp4` is a two-second, silent, 320 × 180 H.264 clip. The first
quarter-second is red and the remainder is green. The fixture uses FFmpeg 9.0.2
and is distributed under the [repository's MIT license](../../../../LICENSE).
It contains no third-party media.

The pinned fixture is 2,293 bytes with SHA-256
`6b4313ca6b5229bb432fd68ad60d8c13d371770e3d295d450705207f44bde94c`.

```sh
ffmpeg -hide_banner -loglevel error \
  -f lavfi -i 'color=c=red:s=320x180:r=12:d=0.25' \
  -f lavfi -i 'color=c=lime:s=320x180:r=12:d=1.75' \
  -filter_complex '[0:v][1:v]concat=n=2:v=1:a=0' \
  -an -c:v libx264 -threads 1 -pix_fmt yuv420p -movflags +faststart v2/red-green.mp4
```

Keep the checked-in bytes for validation. A different FFmpeg build can
produce different encoding bytes.
