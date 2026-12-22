# Changelog

## [0.6.1](https://github.com/leonqadirie/soundcheck/compare/v0.6.0...v0.6.1) (2026-12-22)


### Bug Fixes

* **assigns:** distinguish conditional reads from reads on every render ([#103](https://github.com/leonqadirie/soundcheck/issues/103)) ([@leonqadirie](https://github.com/leonqadirie)) ([d1ee43f](https://github.com/leonqadirie/soundcheck/commit/d1ee43f45675cf0ccd6b9daa821bee7313a23534))
* **assigns:** track nested socket writes, callbacks and dynamic keys ([#107](https://github.com/leonqadirie/soundcheck/issues/107)) ([@leonqadirie](https://github.com/leonqadirie)) ([c17bf58](https://github.com/leonqadirie/soundcheck/commit/c17bf58849f61e65c5b6277fdb997b7513531fb5))
* **config:** honor one-element Credo check entries ([#96](https://github.com/leonqadirie/soundcheck/issues/96)) ([@leonqadirie](https://github.com/leonqadirie)) ([366509b](https://github.com/leonqadirie/soundcheck/commit/366509b1f5ce97811f50042c15d44f31e6d274fd))
* **events:** check braced literals, lifecycle pushes and recovery events while respecting dynamic options ([#109](https://github.com/leonqadirie/soundcheck/issues/109)) ([@leonqadirie](https://github.com/leonqadirie)) ([307b62a](https://github.com/leonqadirie/soundcheck/commit/307b62a29f33ef7b8186ea26b7a8b7c80d1610f8))
* **events:** spare possibly used handlers without hiding unrelated unused events ([#110](https://github.com/leonqadirie/soundcheck/issues/110)) ([@leonqadirie](https://github.com/leonqadirie)) ([cc8955b](https://github.com/leonqadirie/soundcheck/commit/cc8955b2716722ed7e2314971ae12d5b9accbd5f))
* **forms:** require id and phx-change for custom form recovery ([#108](https://github.com/leonqadirie/soundcheck/issues/108)) ([@leonqadirie](https://github.com/leonqadirie)) ([64f5a77](https://github.com/leonqadirie/soundcheck/commit/64f5a77ebb32b8b7e38e439085d1df2d52f90762))
* **graph:** analyze colocated LiveComponent templates ([#97](https://github.com/leonqadirie/soundcheck/issues/97)) ([@leonqadirie](https://github.com/leonqadirie)) ([ad7b025](https://github.com/leonqadirie/soundcheck/commit/ad7b025d9eaa1e45eaa717b270a90ee49a6f2de1))
* **heex:** don't count reads in piped conditionals as certain ([#114](https://github.com/leonqadirie/soundcheck/issues/114)) ([@leonqadirie](https://github.com/leonqadirie)) ([1b3e335](https://github.com/leonqadirie/soundcheck/commit/1b3e335abda907077ebdf4879efbb15af3b972f4))
* **heex:** match LiveView parsing and cover fuzz regressions ([#89](https://github.com/leonqadirie/soundcheck/issues/89)) ([@leonqadirie](https://github.com/leonqadirie)) ([227e088](https://github.com/leonqadirie/soundcheck/commit/227e088545c98f9bbb7442c40dcfcadcc3c1474a))
* **hooks:** locate and report unused hooks re-exported by index files ([#105](https://github.com/leonqadirie/soundcheck/issues/105)) ([@leonqadirie](https://github.com/leonqadirie)) ([79ab8fc](https://github.com/leonqadirie/soundcheck/commit/79ab8fc918f68de52c77c8dc55d8cf7c4723db86))
* **hooks:** recognize runtime colocated hooks without an import ([#104](https://github.com/leonqadirie/soundcheck/issues/104)) ([@leonqadirie](https://github.com/leonqadirie)) ([8ef1f31](https://github.com/leonqadirie/soundcheck/commit/8ef1f318e29c5d0d90acf76000fb1ffae7bf29a1))
* **mount:** follow connected? guards and report work reachable in both mounts ([#106](https://github.com/leonqadirie/soundcheck/issues/106)) ([@leonqadirie](https://github.com/leonqadirie)) ([e9517dc](https://github.com/leonqadirie/soundcheck/commit/e9517dc45746d5aa0ee62ba01dd090e074e19aa4))
* **navigation:** ignore URL fragments when matching routes ([#94](https://github.com/leonqadirie/soundcheck/issues/94)) ([@leonqadirie](https://github.com/leonqadirie)) ([c6e752e](https://github.com/leonqadirie/soundcheck/commit/c6e752e6c26f8da43cbb043abc2164528a5ea01b))
* **streams:** distinguish unknown stream attributes from missing ones ([#100](https://github.com/leonqadirie/soundcheck/issues/100)) ([@leonqadirie](https://github.com/leonqadirie)) ([9fcea44](https://github.com/leonqadirie/soundcheck/commit/9fcea4477844bc821b6d2482767bb476a8263b79))
* **suppression:** end each directive at its comment terminator ([#101](https://github.com/leonqadirie/soundcheck/issues/101)) ([@leonqadirie](https://github.com/leonqadirie)) ([f8285d3](https://github.com/leonqadirie/soundcheck/commit/f8285d3148e8e4781a588fa47009b4686758a87c))
* **task:** keep project compiler output out of JSON and SARIF reports ([#98](https://github.com/leonqadirie/soundcheck/issues/98)) ([@leonqadirie](https://github.com/leonqadirie)) ([a07ea9c](https://github.com/leonqadirie/soundcheck/commit/a07ea9c8fb687c47608ffd36747b9e56f9de5c01))
* **task:** skip unreadable Elixir files instead of crashing ([#99](https://github.com/leonqadirie/soundcheck/issues/99)) ([@leonqadirie](https://github.com/leonqadirie)) ([4df67ac](https://github.com/leonqadirie/soundcheck/commit/4df67acef104e68fc585d794b8c8c1acbcd95129))


### Performance Improvements

* **suppression:** skip comment parsing in files without directives ([#102](https://github.com/leonqadirie/soundcheck/issues/102)) ([@leonqadirie](https://github.com/leonqadirie)) ([def1791](https://github.com/leonqadirie/soundcheck/commit/def1791dcc29250e5500d46a5442b8e5efc18008))

## [0.6.0](https://github.com/leonqadirie/soundcheck/compare/v0.5.0...v0.6.0) (2026-12-15)


### ⚠ BREAKING CHANGES

* give each rule domain its own four-digit ID family ([#85](https://github.com/leonqadirie/soundcheck/issues/85))

### Features

* configure mix soundcheck's analysis scope in .credo.exs ([#59](https://github.com/leonqadirie/soundcheck/issues/59)) ([@leonqadirie](https://github.com/leonqadirie)) ([24dac25](https://github.com/leonqadirie/soundcheck/commit/24dac254e444d3d8a9814cecad3ae3da0464655d))
* share rule config and reporting between Credo and mix soundcheck ([#70](https://github.com/leonqadirie/soundcheck/issues/70)) ([@leonqadirie](https://github.com/leonqadirie)) ([a9583ae](https://github.com/leonqadirie/soundcheck/commit/a9583ae2717a2e28deeb66f1a2cd03d7a08136c2))
* share rule config and reporting policy between Credo and mix soundcheck ([@leonqadirie](https://github.com/leonqadirie)) ([a9583ae](https://github.com/leonqadirie/soundcheck/commit/a9583ae2717a2e28deeb66f1a2cd03d7a08136c2))


### Bug Fixes

* check forwarded click payloads and share event traversal ([#63](https://github.com/leonqadirie/soundcheck/issues/63)) ([@leonqadirie](https://github.com/leonqadirie)) ([22ccf42](https://github.com/leonqadirie/soundcheck/commit/22ccf42767da7d9ef2af285fb4065fabc267275c))
* **cli:** ignore repeated ids in --only ([#79](https://github.com/leonqadirie/soundcheck/issues/79)) ([@leonqadirie](https://github.com/leonqadirie)) ([f9806b5](https://github.com/leonqadirie/soundcheck/commit/f9806b56b075ea52bbaa23c5551ffc4df547b385))
* **docs:** label default-on checks as enabled in HexDocs ([#77](https://github.com/leonqadirie/soundcheck/issues/77)) ([@leonqadirie](https://github.com/leonqadirie)) ([c1b2104](https://github.com/leonqadirie/soundcheck/commit/c1b2104b4ff9f6d7a3a260d95791722ae901fef7))
* fail mix soundcheck runs that check less than asked ([#57](https://github.com/leonqadirie/soundcheck/issues/57)) ([@leonqadirie](https://github.com/leonqadirie)) ([6e3beab](https://github.com/leonqadirie/soundcheck/commit/6e3beab26f086dad5292475519dae596e7436cbc))
* **forms:** share one form_tags param across the form checks ([#83](https://github.com/leonqadirie/soundcheck/issues/83)) ([@leonqadirie](https://github.com/leonqadirie)) ([9f3911d](https://github.com/leonqadirie/soundcheck/commit/9f3911df6ca0cad454aec5f8414a34ba7b60f39b))
* honor explicit js_paths under vendor directories ([#55](https://github.com/leonqadirie/soundcheck/issues/55)) ([@leonqadirie](https://github.com/leonqadirie)) ([32db8e9](https://github.com/leonqadirie/soundcheck/commit/32db8e9d7a09b0e8fc4d887761333f8151b0e308))
* prefix the text summary with soundcheck: ([#87](https://github.com/leonqadirie/soundcheck/issues/87)) ([@leonqadirie](https://github.com/leonqadirie)) ([5b43556](https://github.com/leonqadirie/soundcheck/commit/5b435563f6d3c989a13d895ad0938cd98ea79691))
* refuse --path with --write-baseline ([#56](https://github.com/leonqadirie/soundcheck/issues/56)) ([@leonqadirie](https://github.com/leonqadirie)) ([7e2a13b](https://github.com/leonqadirie/soundcheck/commit/7e2a13bd051a94a00599a556ad0b61e9b867a95d))
* reject malformed compiled component attrs ([#60](https://github.com/leonqadirie/soundcheck/issues/60)) ([@leonqadirie](https://github.com/leonqadirie)) ([322e33e](https://github.com/leonqadirie/soundcheck/commit/322e33e1bd15be1331fddf552753f9ab8142e07d))
* **SC001:** report JavaScript findings under Credo ([#84](https://github.com/leonqadirie/soundcheck/issues/84)) ([@leonqadirie](https://github.com/leonqadirie)) ([7d942d0](https://github.com/leonqadirie/soundcheck/commit/7d942d0a2e358cb02b85b0042da13d1dea2bb2d7))
* **SC305:** flag constant id expressions on stream children ([#78](https://github.com/leonqadirie/soundcheck/issues/78)) ([@leonqadirie](https://github.com/leonqadirie)) ([d06067a](https://github.com/leonqadirie/soundcheck/commit/d06067a2df6eaa4155ea5412dabcba3b43893365))
* **SC310:** stop counting stream_configure as defining a stream ([#76](https://github.com/leonqadirie/soundcheck/issues/76)) ([@leonqadirie](https://github.com/leonqadirie)) ([eddf804](https://github.com/leonqadirie/soundcheck/commit/eddf8049b8b28964ff803e9a18dadbd75ff66ba0))
* **SC313:** skip loops whose live_component module is computed ([#75](https://github.com/leonqadirie/soundcheck/issues/75)) ([@leonqadirie](https://github.com/leonqadirie)) ([9b55088](https://github.com/leonqadirie/soundcheck/commit/9b55088bf5e68796ee938ed2efc69a102fe925ae))
* **SC502, SC309:** count context calls and agree on Ecto.Query ([#81](https://github.com/leonqadirie/soundcheck/issues/81)) ([@leonqadirie](https://github.com/leonqadirie)) ([a6e4cdf](https://github.com/leonqadirie/soundcheck/commit/a6e4cdf42637740c4a95a60b68c2c9f480fa747d))
* **SC901:** require role, tabindex, and a key handler ([#82](https://github.com/leonqadirie/soundcheck/issues/82)) ([@leonqadirie](https://github.com/leonqadirie)) ([9b4fb0c](https://github.com/leonqadirie/soundcheck/commit/9b4fb0c3faedb8a775879a5f05796fdb8a391609))
* **suppression:** match wildcards only against ids of their width ([#80](https://github.com/leonqadirie/soundcheck/issues/80)) ([@leonqadirie](https://github.com/leonqadirie)) ([395a368](https://github.com/leonqadirie/soundcheck/commit/395a368661d3121041f292fe6f763a7af650ebfa))


### Code Refactoring

* give each rule domain its own four-digit ID family ([#85](https://github.com/leonqadirie/soundcheck/issues/85)) ([@leonqadirie](https://github.com/leonqadirie)) ([ee902cd](https://github.com/leonqadirie/soundcheck/commit/ee902cd3264fd6b23afd809a1f9c2a99761a4e28))

## [0.5.0](https://github.com/leonqadirie/soundcheck/compare/v0.4.0...v0.5.0) (2026-12-13)


### Features

* colour mix soundcheck text output and link checks to docs ([#41](https://github.com/leonqadirie/soundcheck/issues/41)) ([0e789a4](https://github.com/leonqadirie/soundcheck/commit/0e789a4dd43fea9f5cab81ff68e65d73292c85cb))


### Bug Fixes

* abort --write-baseline when a file does not parse ([#51](https://github.com/leonqadirie/soundcheck/issues/51)) ([8b2c6cf](https://github.com/leonqadirie/soundcheck/commit/8b2c6cf02db2c0b2838bb044246a45862b49f88f))
* count diagnostic columns in Unicode codepoints ([#46](https://github.com/leonqadirie/soundcheck/issues/46)) ([6fb6ba3](https://github.com/leonqadirie/soundcheck/commit/6fb6ba329d0a1f8b7083f1ebc5ed80ea26e6c484))
* extract each JavaScript file once when js_paths overlap ([#47](https://github.com/leonqadirie/soundcheck/issues/47)) ([e670dc3](https://github.com/leonqadirie/soundcheck/commit/e670dc363f8728c30b75d3b3e58b40e67db83f34))
* follow sockets into imported and default-argument helpers ([#49](https://github.com/leonqadirie/soundcheck/issues/49)) ([926e600](https://github.com/leonqadirie/soundcheck/commit/926e60091700284648eb6710865d9db7723831db))
* keep every owner of a template file that several modules embed ([#52](https://github.com/leonqadirie/soundcheck/issues/52)) ([89533b3](https://github.com/leonqadirie/soundcheck/commit/89533b313352d30d7a85aae0d0bf44c866a05ab8))
* match Phoenix modules through the calling module's aliases ([#50](https://github.com/leonqadirie/soundcheck/issues/50)) ([b6af168](https://github.com/leonqadirie/soundcheck/commit/b6af168fd22aa379c32fa15e535207ab252e10ec))
* record assigns written through a piped remote call ([#48](https://github.com/leonqadirie/soundcheck/issues/48)) ([3bb21d0](https://github.com/leonqadirie/soundcheck/commit/3bb21d048b3b0051cd99572bb145fd653ecda2c5))


### Performance Improvements

* read each helper function once when resolving socket names ([#45](https://github.com/leonqadirie/soundcheck/issues/45)) ([e4e9aca](https://github.com/leonqadirie/soundcheck/commit/e4e9aca9b12738581fb1fbe0b0880a3948b91c36))

## [0.4.0](https://github.com/leonqadirie/soundcheck/compare/v0.3.2...v0.4.0) (2026-12-02)


### Features

* follow `attach_hook/4` into project helper functions ([#36](https://github.com/leonqadirie/soundcheck/issues/36)) ([41e76a1](https://github.com/leonqadirie/soundcheck/commit/41e76a1440a07aacd275fb2307eee6fe06883392))

## [0.3.2](https://github.com/leonqadirie/soundcheck/compare/v0.3.1...v0.3.2) (2026-11-25)


### Performance Improvements

* remove per-call scans that made checks scale quadratically ([#35](https://github.com/leonqadirie/soundcheck/issues/35)) ([a0b08d7](https://github.com/leonqadirie/soundcheck/commit/a0b08d76d908b87e0e1e23c0511f205d2a303099))
* remove quadratic work from route matching and delegation lookup ([#33](https://github.com/leonqadirie/soundcheck/issues/33)) ([2965073](https://github.com/leonqadirie/soundcheck/commit/29650731cffe77199b982c775436611112321429))

## [0.3.1](https://github.com/leonqadirie/soundcheck/compare/v0.3.0...v0.3.1) (2026-11-25)


### Performance Improvements

* reduce memory usage ([adde39b](https://github.com/leonqadirie/soundcheck/commit/adde39b392e41a226c6970d57b460a3b19560219))
* store graph links without copies of graph terms ([#30](https://github.com/leonqadirie/soundcheck/issues/30)) ([3c6673c](https://github.com/leonqadirie/soundcheck/commit/3c6673c2901aa2286374cf199709870df736ddbc))

## [0.3.0](https://github.com/leonqadirie/soundcheck/compare/v0.2.1...v0.3.0) (2026-11-19)


### Features

* infer LiveView hosts for SC701 and SC703 ([#27](https://github.com/leonqadirie/soundcheck/issues/27)) ([b84a4d2](https://github.com/leonqadirie/soundcheck/commit/b84a4d23e8f27f4e544f979fb0d6b7417fd0a342))


### Bug Fixes

* mark patches from unrouted LiveViews as unverifiable ([#24](https://github.com/leonqadirie/soundcheck/issues/24)) ([e1f2f56](https://github.com/leonqadirie/soundcheck/commit/e1f2f560c95fce48a684ead24c675ad4fc56746b))

## [0.2.1](https://github.com/leonqadirie/soundcheck/compare/v0.2.0...v0.2.1) (2026-11-14)


### Bug Fixes

* treat compound connected? conditions as guards ([#21](https://github.com/leonqadirie/soundcheck/issues/21)) ([81b2645](https://github.com/leonqadirie/soundcheck/commit/81b2645817e23a02666bae653954bd4683f48570)), closes [#20](https://github.com/leonqadirie/soundcheck/issues/20)

## [0.2.0](https://github.com/leonqadirie/soundcheck/compare/v0.1.0...v0.2.0) (2026-11-13)


### ⚠ BREAKING CHANGES

* under Credo, files in test directories no longer enter the graph. A project that sets a check's excluded_paths to [] to analyze LiveViews under test/ must also set the plugin's graph_excluded_paths, for example {Soundcheck, [graph_excluded_paths: []]}.

### Bug Fixes

* leave test files out of the graph Credo builds ([#18](https://github.com/leonqadirie/soundcheck/issues/18)) ([88c6951](https://github.com/leonqadirie/soundcheck/commit/88c695179a31bb1e6e2f4f2838538bb621210c3f))
* read one set of default sources in every mode ([#17](https://github.com/leonqadirie/soundcheck/issues/17)) ([bcfc2c6](https://github.com/leonqadirie/soundcheck/commit/bcfc2c6e3e53ed0af6596e8421eef0f77a5ecc0d))
* stop counting atom values as assigned keys ([#13](https://github.com/leonqadirie/soundcheck/issues/13)) ([97e1757](https://github.com/leonqadirie/soundcheck/commit/97e175716d39830edae3ea30ef1f3a97ce7da50b))

## 0.1.0 (2026-11-11)


### Features

* add a benchee suite for local A/B performance comparisons ([9a1106e](https://github.com/leonqadirie/soundcheck/commit/9a1106e9b7b22d80d68a2c1343e6572bd2d776a8))
* add an error-tolerant HEEx parser and ~H sigil discovery ([3ecde09](https://github.com/leonqadirie/soundcheck/commit/3ecde09b5035bf9e5666bb14e76647524821663f))
* add mix soundcheck to run the checks without Credo ([fbd1961](https://github.com/leonqadirie/soundcheck/commit/fbd196180ff4124f232c98ea7bdafeb64ee2e9c9))
* add the Igniter installer ([bb14cee](https://github.com/leonqadirie/soundcheck/commit/bb14cee933bf4b8ca01a38b281c9da368e794872))
* add the run cache and compute-once server ([c181c08](https://github.com/leonqadirie/soundcheck/commit/c181c086ce80818a89687ca060d53b3609153eef))
* build the per-run graph and run checks as a Credo plugin ([38e0a55](https://github.com/leonqadirie/soundcheck/commit/38e0a55a038605f858dbd52a7a3ebffad97db653))
* check assigns and component attrs against their reads ([94d834b](https://github.com/leonqadirie/soundcheck/commit/94d834b33cad767cb36fa20a3a8e70e11eecaa02))
* check JavaScript hooks against templates and server pushes ([3cf3910](https://github.com/leonqadirie/soundcheck/commit/3cf39107576d16b3ffd7acc6a1a2922fca56ef44))
* check messages, async results, and callback matches ([e916d4f](https://github.com/leonqadirie/soundcheck/commit/e916d4f78938e2608f128127b1c6b62bdcda0c2a))
* check navigation, mount hooks, and authorization ([d4ab6e6](https://github.com/leonqadirie/soundcheck/commit/d4ab6e62dbd9968f09f3cb12a0de9b20cf076f74))
* check streams and uploads ([a567983](https://github.com/leonqadirie/soundcheck/commit/a56798319eeab9497b5bf2ea5fb4740fc1b9ddde))
* check template events against handle_event clauses ([06fe45a](https://github.com/leonqadirie/soundcheck/commit/06fe45a7ac497c0355509ae52a965bbeb5840b8d))
* check template hygiene, blocking work, and suppression comments ([1e46387](https://github.com/leonqadirie/soundcheck/commit/1e46387fe24c101188d1d0759b0186fe9b68c027))
* extract LiveView hook facts from JavaScript sources ([f6c2c34](https://github.com/leonqadirie/soundcheck/commit/f6c2c34f063996014fadab0ae0307f879ed91668))
* read compiled modules and index modules from source ([378373c](https://github.com/leonqadirie/soundcheck/commit/378373c7cb118602943bca9eef54a05332abdbc5))

## Changelog

All notable changes to this project will be documented in this file.
