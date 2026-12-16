# Roadmap

## Milestone 1: regression tests and fixes from the exfuzz evaluation

Each bug gets a regression test that fails before the fix.

- [x] HEEx `phx-no-curly-interpolation`: `<br>`, `<img>` and `<input>` suppress a following expression outside the block (LiveView 1.2.17 does not count void tags)
- [x] HEEx `phx-no-curly-interpolation`: `</script>` or `</style>` re-enables interpolation too early
- [ ] JS hook extraction: `pushEvent("s\u0061ve")` yields `su0061ve` instead of `save`; `\x` escapes fail too
- [ ] `Baseline.render` truncates a 4,097-character path, so `entries` rejects the file

## Milestone 2: opt-in exfuzz pilot

- [ ] Pilot exfuzz targets behind an opt-in flag (separate thread)
