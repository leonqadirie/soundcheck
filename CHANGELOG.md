# Changelog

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
