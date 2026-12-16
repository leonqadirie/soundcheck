# Roadmap

## Milestone 1: regression tests and fixes from the exfuzz evaluation

Each bug gets a regression test that fails before the fix.

- [x] HEEx `phx-no-curly-interpolation`: `<br>`, `<img>` and `<input>` suppress a following expression outside the block (LiveView 1.2.17 does not count void tags)
- [x] HEEx `phx-no-curly-interpolation`: `</script>` or `</style>` re-enables interpolation too early
- [x] JS hook extraction: `pushEvent("s\u0061ve")` yields `su0061ve` instead of `save`; `\x` escapes fail too
- [x] `Baseline.render` truncates a 4,097-character path, so `entries` rejects the file

Found while fixing, not yet fixed:

- [ ] HEEx parser void list: soundcheck treats `embed`, `track` and `wbr` as void, but LiveView 1.2.17 does not, and LiveView treats `command` as void. `<div><wbr>x</wbr></div>` reports an unmatched `</wbr>` that LiveView accepts.

## Milestone 2: opt-in exfuzz pilot

`mix test` replays each target's seeds and saved failing inputs. Only `mix fuzz` (or `task fuzz`) fuzzes, so fuzzing stays opt-in.

- [x] Add `ex_fuzz` 0.2.2 as a dev/test dependency. Measured on Linux x86_64: `mix deps.get` 2.1 s (adds `ex_fuzz` and `rustler_precompiled`), first compile 1.6 s including a 4.7 MB precompiled NIF download, `mix test` unchanged at about 7 s.
- [ ] Fuzz target: HEEx parser vs LiveView 1.2.17 (differential)
- [ ] Fuzz target: JS hook event extraction
- [ ] Opt-in runner and nightly CI job, about 60 s per target
- [ ] Measure fuzzing cost and record bugs found (report only, no fixes)
