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
- [x] Fuzz target: HEEx parser vs LiveView 1.2.17 (differential), in `test/soundcheck/heex/differential_test.exs`. It seeds from the curated cases, confirms each mismatch with a full LiveView compile, and ignores the known mismatches below. Fuzz workers build into `_build/fuzz` without `test/support/fixtures`, because ex_fuzz aborts on modules without debug info and six fixtures omit it on purpose.
- [x] Fuzz target: JS hook event extraction, in `test/soundcheck/js/extractor_test.exs`. It encodes a generated event name as a JS string literal in one of five ways (plain, `\u{...}`, `\uXXXX` with surrogate pairs, `\x`, template literal; checked against Node) and asserts `pushEvent` and `handleEvent` yield that name. It also runs the extractor on the raw name as arbitrary source. Restoring the pre-fix lexer makes its seeds fail.
- [x] Opt-in runner and nightly CI job, about 60 s per target: `task fuzz` (set `FUZZ_MS` to change the budget) and `.github/workflows/fuzz.yml`, which runs nightly and on demand, never on pull requests. The job caches its build and fuzzing progress between nights and uploads failing inputs as an artifact. `mix fuzz` now prefers the test env so it skips the dev-only lint tools.
- [x] Measure fuzzing cost and record bugs found (report only, no fixes)

Measured costs, on a 4-vCPU Linux orb:

- `mix test`: unchanged at about 7 s. Replaying both targets' seeds takes under 0.1 s.
- `task fuzz` at 60 s per target: 2 min 26 s wall time with a warm build. Each target spends about 13 s starting up (compile check, then instrumenting soundcheck and the dependency modules it reaches) before fuzzing.
- A cold build adds about 55 s before the first input, because the parent compiles `_build/test` and the worker compiles `_build/fuzz`. A cold nightly run should take about 3.5 min; this is unmeasured on GitHub, since scheduled workflows only run from the default branch.
- Throughput: 8,000 to 10,000 inputs/s for the HEEx target (about 510,000 in 60 s) and 6,300 to 7,700 inputs/s for the JS target (about 430,000).
- Disk: `_build/fuzz` 27 MB, fuzzing progress cache 2.5 MB.
- Triage was the main cost. On a fresh corpus, the HEEx target found a new mismatch within 1 to 24 s each time until the skip list covered the bugs below. The JS target found nothing in 60 s; restoring the pre-fix lexer makes its seeds fail.
- Setup snag: ex_fuzz instruments every project module and aborts on any module without debug info, with no way to exclude one. Hence the separate fuzz build that leaves out `test/support/fixtures`.

Found by fuzzing. Each one is a template LiveView 1.2.17 compiles that soundcheck parsed differently. The HEEx fuzz target (`known_mismatch?/1`) still skips the open ones, the slot bug below and the void-tag list mismatch in Milestone 1; remove a skip when its bug is fixed.

- [x] Doctype: LiveView keeps `<!DOCTYPE ...>` as text up to `>`, but soundcheck lexed inside it. `<!DOCTYPE {>` reported an unclosed `{`, `<!doctype {html}>` yielded a body expression, and `<!doctype <div>` opened a tag.
- [x] Attribute names: LiveView accepts `<` and `{` inside an attribute name (`<p x<y>`, `<div a{b="x">`, `<a b="x"<c="y">`); soundcheck reported "unexpected character in tag" or an unclosed `{`.
- [x] Tag names: LiveView takes any character but whitespace, `/`, `>`, `=` and quotes in a tag name (`<1a>`, `<_a>`, `<é>`, `<diµ>`). Soundcheck kept `<1a>` as text and split `<diµ>` into tag `di` with attribute `µ`, so `<1a></1a>` reported an unmatched closing tag and attributes on such tags were invisible to checks.
- [x] HTML comments: LiveView runs EEx inside them, so `<!-- <%= @x %> -->` reads `@x`, and `<!-- <% if @x do %> -->...<!-- <% end %> -->` wraps the markup between. Soundcheck treated the whole comment as inert. It now splits a comment into fragments around its EEx tags; `{@x}` inside a comment stays literal, as in LiveView.
- [x] EEx tag classification used ASCII word boundaries and raw text: `<% else! %>`, `<% else? %>` and `<% endË %>` counted as clauses, `<%= f ÿdo %>` opened a block, and a trailing `->` or `do` inside an Elixir comment (`<% x #-> %>`, `<%=# for x <- @xs do %>`) counted as a clause or block. The lexer now takes each tag's kind from `EEx.tokenize/2`.
- [x] EEx escape and markers: LiveView reads `<%%` as `<%`, so `phx-click="s<%%"` is event `s<%`; soundcheck kept `s<%%`. EEx also accepts the `<%/` and `<%|` markers on clause and end tags, so `<%= f do %>a<%/end %>` compiles, while soundcheck reported an unclosed EEx block. Soundcheck now decodes `<%%` in text, names and values while spans and expression ASTs keep source positions (LiveView's columns shift left after each `<%%`, so the differential test compares structure only there), and reports `<%/` and `<%|` on other tags as unsupported, as EEx does.
- [ ] Slots (LiveView is lenient here): LiveView compiles a slot closed by another slot's name, `<.t><:a>x</:b></.t>`; soundcheck reports unmatched and unclosed tags. Likely a LiveView bug rather than a soundcheck one.

The six fixes leave parsing and full analysis about as fast as before, measured with the bench suite's `templates` and `e2e` groups against 949581f, two alternating rounds per side on a 4-vCPU orb:

- Real templates (109 from Phoenix LiveDashboard, live_beats and LiveView's own `lib`): 0.21 ms per template before, 0.20 ms after; memory 111 KB to 116 KB per template.
- Corpus templates (222): 0.115 ms to 0.118 ms per template, within noise; memory unchanged.
- Large templates: joined markup (533 KB) 8% faster, EEx-heavy (224 KB) 19% faster with 12% more memory, comment-heavy (99 KB) 18% slower with 29% more memory, because the EEx inside its comments is now parsed.
- Full analysis (`Runner.run/1`): memory and reductions unchanged; time differences stayed inside the 15 to 30% spread between two runs of the same commit.
