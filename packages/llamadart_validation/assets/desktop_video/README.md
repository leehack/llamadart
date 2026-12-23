# Desktop video fixture

`v1/red.mp4` is a two-second, silent, solid red 320 × 180 H.264 clip generated
for this repository with FFmpeg 9.0.2. It contains no third-party media.
The pinned fixture is 2,274 bytes with SHA-256
`627345b20e083eea4ab483adcb07b2f6203796d1302f223733e033daa068b148`.

```sh
ffmpeg -hide_banner -loglevel error -f lavfi -i 'color=c=red:s=320x180:r=12:d=2' \
  -an -c:v libx264 -threads 1 -pix_fmt yuv420p -movflags +faststart v1/red.mp4
```

Keep the checked-in bytes for validation. A different FFmpeg build can
produce different encoding bytes.
