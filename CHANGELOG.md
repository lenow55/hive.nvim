# Changelog

## [4.3.0](https://github.com/lenow55/hive.nvim/compare/v4.2.0...v4.3.0) (2026-12-25)


### Features

* **picker:** drop conflicting gm default, add :HiveAgents, and make … ([7d2f5bf](https://github.com/lenow55/hive.nvim/commit/7d2f5bfb96abeb785d0e6fa6644e81cc06fdc753))
* **picker:** drop conflicting gm default, add :HiveAgents, and make picker keymaps configurable ([c33b7ff](https://github.com/lenow55/hive.nvim/commit/c33b7ff70ece8fdf140908b8b1e9a8f32f80fe1d))

## [4.2.0](https://github.com/lenow55/hive.nvim/compare/v4.1.0...v4.2.0) (2026-12-18)


### Features

* **approval:** track tool awaiting_approval state in hierarchy and state manager ([0f8b811](https://github.com/lenow55/hive.nvim/commit/0f8b81171cc06a096b15fadc92b4140ff38e4ad5))
* **hub:** display tool approval required state in Chat Hub (gA) ([e4b8381](https://github.com/lenow55/hive.nvim/commit/e4b8381b4828044f97ce39c6abbaf213e6e63303))
* **spinner:** show tool approval status and wake spinner for async subagents ([57ade1f](https://github.com/lenow55/hive.nvim/commit/57ade1f144b3a5a29e9e22b81ff13a76b96106ef))
* **status-board:** show tool approval required for task, consult, and team subagents ([80a7eb0](https://github.com/lenow55/hive.nvim/commit/80a7eb0899e08caafca2e536d3f9e4f138d09851))
* **winbar:** show tool approval badges on parent and child chats ([d4c9bc3](https://github.com/lenow55/hive.nvim/commit/d4c9bc37a261b0abc32a2eebcf8d801341e81490))


### Bug Fixes

* **approval:** address code review findings (winbar teardown, synthetic state leak, fast-event safety, spinner root/animation) ([061244b](https://github.com/lenow55/hive.nvim/commit/061244b0436011c6dd760b8d7c2432c9a5ed1efa))
* **approval:** guard minimal test mocks for hierarchy.get_session and state.get_parent ([0124fcf](https://github.com/lenow55/hive.nvim/commit/0124fcfa2eabb5f00728d4de7f74e56d4797af4f))
* **cleanup:** reset diagnostics before deleting chat buffers in autocmds ([88fec64](https://github.com/lenow55/hive.nvim/commit/88fec641d220da2f9da4bff6e281f67a37ae166c))

## [4.1.0](https://github.com/lenow55/hive.nvim/compare/v4.0.0...v4.1.0) (2026-12-16)


### Features

* **team:** validate source_task_id DAG (existence + cycle detection) ([8515996](https://github.com/lenow55/hive.nvim/commit/851599605e3a724d0f9eeb82dfbf04434126aa0f))


### Bug Fixes

* **team:** add idempotent teardown protocol for participants ([12a172e](https://github.com/lenow55/hive.nvim/commit/12a172ee7a865bfd64d23cb712dad459592f9084))
* **team:** generation gating for timer/idle races, atomic mailbox read, monotonic team id ([111a5eb](https://github.com/lenow55/hive.nvim/commit/111a5ebe1adb65d720d9cf8adc67bee6d93c4950))
* **team:** status whitelist and reopen invariants in TeamTaskStore ([5d3c59f](https://github.com/lenow55/hive.nvim/commit/5d3c59f0e3e0225c6c0c4bf16b8b06da42c1983d))

## [4.0.0](https://github.com/lenow55/hive.nvim/compare/v3.1.1...v4.0.0) (2026-12-15)


### ⚠ BREAKING CHANGES

* **tools:** remove tools duplicated by codecompanion.nvim builtins

### Features

* **agents:** add per-chat agent config store with hierarchy inheritance ([6c850da](https://github.com/lenow55/hive.nvim/commit/6c850da1497582c1f1c54be79d9ea1d7b6c4a7cd))
* **agents:** add team presets, agent_builder, markdown skills/team_presets, and 4-kind gm picker ([3b0d6e1](https://github.com/lenow55/hive.nvim/commit/3b0d6e12151fe9c02e8eb08e67e46a64d0a3641a))
* **agents:** parse adapter, model, reasoning_effort, and subagents fields ([0cbfc8a](https://github.com/lenow55/hive.nvim/commit/0cbfc8a8445a5cabfcdf6996a1c0bf887af1e527))
* **agents:** wire gts as approval inheritance toggle with close cleanup ([adb498c](https://github.com/lenow55/hive.nvim/commit/adb498c15208bd1c5d270fcc1256a692a857718a))
* **approval:** per-chat toggle and live-sync hook for task/consult subagents ([671265e](https://github.com/lenow55/hive.nvim/commit/671265e6ffb3a4038a4a120304f6f4f1ec63c371))
* **builder:** add agentskills adapter, live catalog validator, and immutable blueprint store ([775c920](https://github.com/lenow55/hive.nvim/commit/775c9201a401cdaca742a2d713f6c48f41016b8c))
* **builder:** add async agent_builder runner, propose_agents, and ]c approval queue UI ([fce1e6f](https://github.com/lenow55/hive.nvim/commit/fce1e6feeff334c9ff24de1bcd77d23f86febc1b))
* **hive:** wire team + build_agent into build agent, ]c keymap, winbar, Chat Hub, and :Hive approve ([0923a7b](https://github.com/lenow55/hive.nvim/commit/0923a7b366d52f358b18bd7b6dcb87b3f37fb167))
* **models:** add per-agent model resolution and cross-adapter reasoning_effort ([2c53c34](https://github.com/lenow55/hive.nvim/commit/2c53c34c69e2dff2c36401d9b19bb8b2ca2750e0))
* **picker:** add interactive per-chat snacks agent & model picker ([36380af](https://github.com/lenow55/hive.nvim/commit/36380af567bd0b1fe4cb8e62c2bae6b2ead2ba07))
* **subagent:** defer delivery in Insert mode and inherit approvals for team/builder ([dbc9ec0](https://github.com/lenow55/hive.nvim/commit/dbc9ec00fb635b00b3e52db8ac97bbf1a30ef455))
* **subagents:** enforce per-agent allowlists and per-chat tool schemas ([5054a9f](https://github.com/lenow55/hive.nvim/commit/5054a9f5e0cd60d5285c84d54bea9e0b447ef757))
* **team:** add DAG dependencies, advisory locks, peer mailbox, and gated auto_validation ([3f79cee](https://github.com/lenow55/hive.nvim/commit/3f79ceec0abf5bfacbe2fc7c0078cd263861612b))
* **team:** add synchronous event bus and coalesced LeaderNotifier ([838ab1b](https://github.com/lenow55/hive.nvim/commit/838ab1b35814f0964070c4e639b7ccbb7461658f))
* **team:** unify event-driven runtime, DAG wakeups, paused steering, and immutable blueprints ([f675982](https://github.com/lenow55/hive.nvim/commit/f67598206ab75869be35224905fe0702b94bb7cb))
* **ui:** show approval inheritance badge in winbar and update docs ([fe7ca0d](https://github.com/lenow55/hive.nvim/commit/fe7ca0d3cceb5675231e10a9f8e9de672ca9b3c4))


### Bug Fixes

* **approval:** guard closing chats on reset and protect _syncing inside pcall ([47709c3](https://github.com/lenow55/hive.nvim/commit/47709c3580b15324af70e4609e82f96aa14dc419))
* **builder,team:** preserve runner tools_config, capture on_completed errors, honor CC tool predicates, resolve custom builders, guard update_task locks and team create ([43a1853](https://github.com/lenow55/hive.nvim/commit/43a1853a161e71a2250f98b9d774c12bb9ed2405))
* **docs:** exclude superpowers plans/specs from VitePress and fix relative spec link ([ba94617](https://github.com/lenow55/hive.nvim/commit/ba94617ca7c5c10c182bfc99cc55385f5465e621))
* **hub:** align active-children count and close the panel test gaps ([94b3ba9](https://github.com/lenow55/hive.nvim/commit/94b3ba91465abb2e41c909ed58f62fdc0d1b22ae))
* **hub:** keep subagent rows durable, live and unit-correct ([95da5f9](https://github.com/lenow55/hive.nvim/commit/95da5f98bcbb922cc309ff66f490164e1e58f092))
* **markdown:** treat bare subagents key as nil and update README and config docs ([dc3f9b9](https://github.com/lenow55/hive.nvim/commit/dc3f9b96ebcc51751ee4cc28489eb5dd639b1212))
* **review:** guard ACP picker crash, sync show_settings YAML, and support mixed-case agent names ([08550ec](https://github.com/lenow55/hive.nvim/commit/08550ecf5d99c5f7fa0a635e526c2b2c6b27ee79))
* **subagent:** flush Select-mode delivery via ModeChanged and match Ctrl-S ([947f6c4](https://github.com/lenow55/hive.nvim/commit/947f6c495dd8710857953c863e320b41dd2baa97))
* **subagents:** guard minimal test mocks for models and hierarchy ([63e4f89](https://github.com/lenow55/hive.nvim/commit/63e4f890e8b9e9691d8da9d16d753befc4a9bdd5))
* **team:** preserve per-chat tools_config on refresh, capture on_completed errors, and sanitize inherit/excluded presets ([07bf709](https://github.com/lenow55/hive.nvim/commit/07bf70973348abce80c73e581419e16a7836d514))


### Code Refactoring

* **tools:** remove tools duplicated by codecompanion.nvim builtins ([eebd8c0](https://github.com/lenow55/hive.nvim/commit/eebd8c08354699111ec083d0491c66ba7e51981f))

## [3.1.1](https://github.com/lenow55/hive.nvim/compare/v3.1.0...v3.1.1) (2026-12-07)


### Bug Fixes

* **subagent:** close the grace window on CodeCompanionRequestStarted ([494f43d](https://github.com/lenow55/hive.nvim/commit/494f43da5f5b0b830b011c9ab247866752518d71))
* **subagent:** decide ChatDone during grace — deliver success, re-arm on error, absorb cancelling ([71bc76b](https://github.com/lenow55/hive.nvim/commit/71bc76b7cf17bdffefe94cdb5b9d182665c94ef7))
* **subagent:** grace re-arm on real user input only + debounce ([ad09d7b](https://github.com/lenow55/hive.nvim/commit/ad09d7b827ef100e20ae306fb202b6758120ee8c))
* **subagent:** keep child chat listeners alive (returning true deletes the autocmd) ([eacf395](https://github.com/lenow55/hive.nvim/commit/eacf395caac2bead3795fa9c9909fe3e7c2c94fa))
* **subagent:** keep the grace window open across a repeated stop ([3f2015f](https://github.com/lenow55/hive.nvim/commit/3f2015f4741a5cd457ac1ab17a1265af0922e367))
* **subagent:** run grace expiry in normal context, drop stale re-arm fires, guarantee batch cleanup ([36df822](https://github.com/lenow55/hive.nvim/commit/36df82216ecae0161c3502e4edaf0a45b14aaee4))
* **swarm,team:** make child turn handlers survive duplicate events ([a89109f](https://github.com/lenow55/hive.nvim/commit/a89109f69a43ffc9e17788ff4beac5477de9a75c))

## [3.1.0](https://github.com/lenow55/hive.nvim/compare/v3.0.0...v3.1.0) (2026-12-03)


### Features

* **task:** grace-окно UX — late delivery, user-activity re-arm, sys-notify ([4c2c552](https://github.com/lenow55/hive.nvim/commit/4c2c552f169720df4b33f70f208b245dcbc39111))


### Bug Fixes

* grace interrupt ([ac26df1](https://github.com/lenow55/hive.nvim/commit/ac26df1b46201ed80b6962fdb3fbfa6288ad5da1))
* Merge pull request [#2](https://github.com/lenow55/hive.nvim/issues/2) from lenow55/fix-grace ([ac26df1](https://github.com/lenow55/hive.nvim/commit/ac26df1b46201ed80b6962fdb3fbfa6288ad5da1))
* **task:** review fixes — hoist format_child_block (drop 700-line forward decl), guard late_aug del-augroup calls ([b6b70fe](https://github.com/lenow55/hive.nvim/commit/b6b70fe0595b74fda2654376268deccc09818baf))

## [3.0.0](https://github.com/lenow55/hive.nvim/compare/v2.0.0...v3.0.0) (2026-12-02)


### ⚠ BREAKING CHANGES

* add team tool and new plan workflow, and fix the prun context
* rename the plugin to hive.nvim and fix the docs site
* Add core features, refactor and enhancements after many manual testing
* **tools:** add prune tool

### Features

* activate sessions by default ([d9c4fa7](https://github.com/lenow55/hive.nvim/commit/d9c4fa7f45fb04c16b63c5286420aa1c06009e0b))
* **adaptes:** move my adapters to the plugin from my config ([004650d](https://github.com/lenow55/hive.nvim/commit/004650dd4fc811b677a64f59b6a36fab5d34888f))
* Add core features, refactor and enhancements after many manual testing ([b338b22](https://github.com/lenow55/hive.nvim/commit/b338b22a74dab68fef3e2f776c0e24edc1992139))
* Add prune UI and fix prune tool for openai repsonses mechanism ([1b66bd0](https://github.com/lenow55/hive.nvim/commit/1b66bd08eecb515cc4aa904089f1a209bcbc1ecf))
* Add readme and docs ([5ca0557](https://github.com/lenow55/hive.nvim/commit/5ca0557e026ad1cdf3092a19a4b5f8eeb77960bb))
* Add session save and restore module ([8cf7aaf](https://github.com/lenow55/hive.nvim/commit/8cf7aafbef3f23eded008bb4b13c349af4026229))
* add some other stuff ([b97cbd4](https://github.com/lenow55/hive.nvim/commit/b97cbd4622d73ff565b7fc73401330c476757992))
* add task tool to orchestrate the sub-agent system ([b393ddc](https://github.com/lenow55/hive.nvim/commit/b393ddcb6aca53032e6fc314d1f5bc65165973d2))
* add team tool and new plan workflow, and fix the prun context ([1fde341](https://github.com/lenow55/hive.nvim/commit/1fde3412238ee4bb1a64bc593dae5ff26c8c69ee))
* **Agent_manager:** Add new Agent Manager UI ([6c03157](https://github.com/lenow55/hive.nvim/commit/6c03157ce4810dbe94b1c5bd48b4e1a4cf84f780))
* **agents:** add cycle agents keymap and some fixes. ([4dae14c](https://github.com/lenow55/hive.nvim/commit/4dae14c498466a0df9bf9c9d2c85fa9ac4ca5c29))
* **agents:** add more agents and enhance prompts ([f55a4cc](https://github.com/lenow55/hive.nvim/commit/f55a4cc9d550492ac4f96f9d81d93e9c4bba3b03))
* **agents:** agent hooks — frontmatter Lua module callbacks for subagent chats ([adddbd4](https://github.com/lenow55/hive.nvim/commit/adddbd4a8e54b4bd810be5d6a41ff0bb3e672c68))
* **agents:** continue refactor agents tool foundation and add consult tool ([af1c2d7](https://github.com/lenow55/hive.nvim/commit/af1c2d78dfeb892211e839e0885870f22b6c3123))
* **agents:** disable built-ins via config, dedupe CC builtin tools, configurable task fallback ([dfac96e](https://github.com/lenow55/hive.nvim/commit/dfac96efe752abd85e6cfb4205c98db3683dbaf3))
* **agents:** move from modes to agents-subagents system ([984eedc](https://github.com/lenow55/hive.nvim/commit/984eedcb2ab64b2f3483ae004d5d5d494f0e7aed))
* **agents:** support is_advisor in markdown frontmatter ([baf2593](https://github.com/lenow55/hive.nvim/commit/baf2593c79f8fe3873b5ba332858c1702941f4e2))
* **ask_user:** ability to hide questions UI and restore it back ([a4c66c0](https://github.com/lenow55/hive.nvim/commit/a4c66c0595f3466864864685ec2ded031aa0da6b))
* **ask_user:** add ask_user tool for interactions questions from LLM ([692827c](https://github.com/lenow55/hive.nvim/commit/692827c1545ffe8ab739425ca6793e23cd09524e))
* **chat_UI:** when closing parent chat, also close all child chats ([8d4b5fb](https://github.com/lenow55/hive.nvim/commit/8d4b5fb2465698a672007100e560dac42a35746b))
* **cmd_runner:** migrate CC cmd_runner and introduce enhancements ([872998b](https://github.com/lenow55/hive.nvim/commit/872998bc81fb9dc4b0df1aeb7e1f29992ab9875b))
* **config:** add config file ([99d0f78](https://github.com/lenow55/hive.nvim/commit/99d0f78e9518ab75158815d66df6eae93f3711b1))
* **consult:** async delivery for consultations (reuse task delivery module) ([73cddd2](https://github.com/lenow55/hive.nvim/commit/73cddd2c41fc18bf91d4405167883cc58d9e0f85))
* **core:** add the main init file ([2d17a52](https://github.com/lenow55/hive.nvim/commit/2d17a52bcc23b7c28ef5e051767c5d70e37ebc20))
* fix the prune tool and add notification for approval request with ([9b902f0](https://github.com/lenow55/hive.nvim/commit/9b902f0eb3df621d70357a0816f5749ee1979cfc))
* **initial:** extract spinner from config to dedicated plugin ([34862bc](https://github.com/lenow55/hive.nvim/commit/34862bc030cd3abd627111939181c1d46f0ef62a))
* **keymaps:** gts — push the current approval mode to all subagents ([9c5b9fb](https://github.com/lenow55/hive.nvim/commit/9c5b9fb146b4ce09e5093f7eed88729dc5520bcb))
* **list_directory:** add hidden option to exclude hidden entries by default ([3a8cfdd](https://github.com/lenow55/hive.nvim/commit/3a8cfdd3d2fe0f78ff2d77724dcf4a1ee34af22f))
* **list_directory:** add tool to list directory contents ([0153815](https://github.com/lenow55/hive.nvim/commit/0153815e824d192f243545a2467777091ff3f022))
* **mode:** Add 2 builtin autonomous agents and way to extend ([0de82ad](https://github.com/lenow55/hive.nvim/commit/0de82adc4c31ca968251ce349a346632b460d175))
* more robust and useful info for sesions ([3810336](https://github.com/lenow55/hive.nvim/commit/3810336f8b00f0d2f1b997902a54caa7dabc1a85))
* **notification:** Add system notification module ([78e6ef6](https://github.com/lenow55/hive.nvim/commit/78e6ef6f67d702d5c96a9a0b6db93e5fd42a4b7f))
* **plugin:** Add main plugin file to be loaded via commands ([413737c](https://github.com/lenow55/hive.nvim/commit/413737ca276944a6ea01cb3bac7e53c9ca94d4b3))
* rename the plugin to hive.nvim and fix the docs site ([58ca93e](https://github.com/lenow55/hive.nvim/commit/58ca93ecd077628e25cc02affb680d997a938c60))
* **skills:** add new neovim tag help skill ([375faf0](https://github.com/lenow55/hive.nvim/commit/375faf026a41c96b241a5393376c468af5898768))
* **skills:** add skills mechanism and tool for agentskills.io method ([514c773](https://github.com/lenow55/hive.nvim/commit/514c773e521b67ce00e4fffd49e40498cc43c3a9))
* **skills:** improve wording to encourage LLM to use skills ([c07b013](https://github.com/lenow55/hive.nvim/commit/c07b013a201337eb782f7be9888363b4a19bc0e8))
* **skils:** improve teh wording and system ([08638a3](https://github.com/lenow55/hive.nvim/commit/08638a354b8a09563c3444586bee11c8030d852d))
* **spinner:** Add interaction CMD to the state ([b7f0f1e](https://github.com/lenow55/hive.nvim/commit/b7f0f1e5c39cb914d0d50f51fcf668c0491f9644))
* **state:** Add inline state ([792d8dc](https://github.com/lenow55/hive.nvim/commit/792d8dc5d565e8d937f5c2c13730afd2e80864e1))
* **state:** refactor spinner and add state‑management foundation ([5c14978](https://github.com/lenow55/hive.nvim/commit/5c1497803a888edebde29334fa353b92f281e456))
* **subagent:** approval mode inheritance (tools.approval_inherit, spawn-time) ([b7e313d](https://github.com/lenow55/hive.nvim/commit/b7e313d5d29c5c104d402ab97f25cbc5a2bdc7ff))
* **subagent:** tools.child_max_duration_ms — hard cap for a single working session (default 0 = off) ([8845eec](https://github.com/lenow55/hive.nvim/commit/8845eec08993e29411575fec7e27db942bb0beb6))
* **subagent:** unified per-parent status board (merged SubAgents block, single spinner for task+consult) ([e2d882e](https://github.com/lenow55/hive.nvim/commit/e2d882e12abb40e503ac8f8e51ee741b51809d15))
* **task:** async_delivery — release the orchestrator at dispatch, deliver batch results when parent is idle ([8f3618b](https://github.com/lenow55/hive.nvim/commit/8f3618b5e0fffa001738dbb3e8d4bc83f78da29d))
* **task:** convert the module to OOP for better state handling ([c3aedad](https://github.com/lenow55/hive.nvim/commit/c3aedadcacde70826f7f545ec8f95c0c17700416))
* **task:** enahnce the task tool massively ([c20cd5f](https://github.com/lenow55/hive.nvim/commit/c20cd5f7fc078c236c305bedb99c6b551f995efc))
* **task:** interrupt grace window (stop/API error) with user resume support ([438fbb1](https://github.com/lenow55/hive.nvim/commit/438fbb118aaac16fb8ee6092ded2907eb8954478))
* **task:** keep completed agents in the status block until the batch finishes (snapshot) ([a22ebca](https://github.com/lenow55/hive.nvim/commit/a22ebcad00513e0d917a9974a9c2fe56285c0847))
* **task:** per-child async result delivery (fast agent no longer waits for the slow one) ([ac4e43c](https://github.com/lenow55/hive.nvim/commit/ac4e43c29ed3e1cce38ce3cc297d28a987955533))
* **todo:** Add new todo tool for task management ([c1b6f44](https://github.com/lenow55/hive.nvim/commit/c1b6f44f80787e5b27a09e36025ad76bead943ae))
* **todo:** Add split todo window and enhance the module ([631c3cd](https://github.com/lenow55/hive.nvim/commit/631c3cdb5275b7c573384f89b814da3d9f5c8dbd))
* **todo:** Add viewer and enhance the todo tool functionality ([baacbe5](https://github.com/lenow55/hive.nvim/commit/baacbe564e17cb55ff5be6a34a74f82fe02ad6d9))
* **todo:** integrate todo in the system ([77a4121](https://github.com/lenow55/hive.nvim/commit/77a4121f8cae7c9cd6a9baa41ae4c61907688fe5))
* **tools:** Adapt to the new Codeocmpanion API chnages ([57c7178](https://github.com/lenow55/hive.nvim/commit/57c717864784e1e7263e6d1332c11fc8582e79e9))
* **tools:** add compat module for compatibility with new and old API ([c74950a](https://github.com/lenow55/hive.nvim/commit/c74950a919e865b7c717273c44e398425c7566a8))
* **tools:** add prune tool ([bddd1c1](https://github.com/lenow55/hive.nvim/commit/bddd1c186885b0a9c9bb5c7b1b03015d3bc50e3e))
* **tools:** expose consult and cleanup todo tools after chat closed ([b82c34e](https://github.com/lenow55/hive.nvim/commit/b82c34e8bf7aaae3b3a5041e6ab4f5e770c36bed))
* **tools:** move main module and get_diagnostic tool from my config ([cde7f8f](https://github.com/lenow55/hive.nvim/commit/cde7f8fc6ea620aaae2f2a5fa9a1385ec5c2a130))
* **toolsUX:** send system notification when Neovim loses focus for ask_user tool ([fdaa438](https://github.com/lenow55/hive.nvim/commit/fdaa438e95d06648204bb98c78e625916596cf32))
* **UI:** add system notification for MacOS and Linux ([98e75a0](https://github.com/lenow55/hive.nvim/commit/98e75a0e878fba2d90c1ace63dc7c71546888dec))
* **UI:** add the config option for scroll ([6cefc3b](https://github.com/lenow55/hive.nvim/commit/6cefc3b1eba4977ddc724b63c2de69ae337d30e6))
* **UI:** center the buffer when agent tools start showing status. ([5264e86](https://github.com/lenow55/hive.nvim/commit/5264e8625d07956b7db73b86bb3c354e53285998))
* update .gitignore ([8acf4c8](https://github.com/lenow55/hive.nvim/commit/8acf4c8abd17f12efea70f13ea59f0b11953456e))
* update docs and update files headers ([0a69945](https://github.com/lenow55/hive.nvim/commit/0a699453b189bf93e1514b8ba58e939b93448646))
* **workflow:** Add stylua code config file ([8d11347](https://github.com/lenow55/hive.nvim/commit/8d1134705a4d5f3b99217d5adf03a44382734ffd))
* **workflow:** adding workflow for test codeocmpanion internal API ([018346d](https://github.com/lenow55/hive.nvim/commit/018346d40184dca3ca5c5f39e18349574ef37c86))
* **workflows:** adding github release workflow and makefile ([01935fb](https://github.com/lenow55/hive.nvim/commit/01935fb0da0a8c29e5153f7f0ea9e7960b0952e0))


### Bug Fixes

* **agents:** add single agent tools visible so check_context keeps them ([999764d](https://github.com/lenow55/hive.nvim/commit/999764d48dcd36fe93fdf9666fd65ac5d1c88ede))
* **agents:** include agent name in hook load logs; drop dead test stub ([a46e6d4](https://github.com/lenow55/hive.nvim/commit/a46e6d48c135b3ca8e12c2a1a33abe434cbabc75))
* **agents:** properly update the agent session name- fix winbar ([7b2b153](https://github.com/lenow55/hive.nvim/commit/7b2b15326a6bf4e5a20385779a72cef2ff0d61a5))
* **agents:** register individual agent tools via add_single_tool (v20 add() treats config as the whole tools table) ([745947d](https://github.com/lenow55/hive.nvim/commit/745947daf061aec61cf1f051f5f7b7b362c4ff5c))
* **agents:** remove old reminders when adding new ones ([1ad123a](https://github.com/lenow55/hive.nvim/commit/1ad123a5adce82f1086247ab89453a676d9d35cf))
* **agents:** resolve tool groups in _add_agent_tools so MCP groups reach child chats ([4655e62](https://github.com/lenow55/hive.nvim/commit/4655e62c1aaadeb2534349e256eb266be66b6721))
* **agents:** review fixes - roster export, Makefile dep rule, check script, param description ([aaea8aa](https://github.com/lenow55/hive.nvim/commit/aaea8aa9990dca53eaf1a16031c1d351f16d5dfa))
* **ask_user:** fix how the context window appears ([65dec03](https://github.com/lenow55/hive.nvim/commit/65dec03f4b16f4d61accbfb529e6a8763d219983))
* **ask_user:** fix system prompt and highlights ([3f4d7ec](https://github.com/lenow55/hive.nvim/commit/3f4d7ec0db4333a53ee4bcaa6725f2ade7062b9e))
* **ci:** clone CodeCompanion for make test + repair compat-check workflow ([0f7d1b0](https://github.com/lenow55/hive.nvim/commit/0f7d1b06a47a2372b50cd01459226b53aff17421))
* **consult:** fix icons and highlights in status ([4470e2e](https://github.com/lenow55/hive.nvim/commit/4470e2e24741ac0d3647058c1e5df29dc1f54963))
* **docs:** fix help message ([02178eb](https://github.com/lenow55/hive.nvim/commit/02178ebe9ac3b24abede5e7b05333793ec650b64))
* fix session snapshot ([9a1cc52](https://github.com/lenow55/hive.nvim/commit/9a1cc520113f2afe292b266dd6a48093ea4e6f64))
* fix swarm to be more resilient if something happened to agents ([4af965d](https://github.com/lenow55/hive.nvim/commit/4af965d3afd0663dc35668c0133330cffde8f96f))
* **list_directory:** fix listing outside CWD ([5aae283](https://github.com/lenow55/hive.nvim/commit/5aae283c7f9ac9565be21e0434fe8158cb6abf9d))
* **lua_workflow:** delete the file corrupting `lazydev` plugin ([b02ca96](https://github.com/lenow55/hive.nvim/commit/b02ca9640d8ff5f3e6fe2e87dc181c7b072b2f6d))
* make default task agent for smaller LLMs ([c18f9bd](https://github.com/lenow55/hive.nvim/commit/c18f9bdaea576e2d1a5b3a3ed7cd1debfb64a47f))
* make it fail gracefully ([d145fc4](https://github.com/lenow55/hive.nvim/commit/d145fc40f9547de05f86d8abd20ad4d2b31d30db))
* make markdown-defined subagents reach the task tool ([f75b866](https://github.com/lenow55/hive.nvim/commit/f75b86641f9d8b08de3bdee779f81d2d396ca6d9))
* **skills:** fix markdown ([7412586](https://github.com/lenow55/hive.nvim/commit/741258642798021b243e7bf7d5bd8737af702ca8))
* **state:** wip ([3ca9620](https://github.com/lenow55/hive.nvim/commit/3ca9620c17fdb0bee8579f70b07e4b46647b7e26))
* **state:** wip - fixing state with tool gaps for confirm() fn ([0c88f97](https://github.com/lenow55/hive.nvim/commit/0c88f97e8c72de5e3bf581434ca59ff2fc075d18))
* **status:** fix highlights ([e468121](https://github.com/lenow55/hive.nvim/commit/e4681214417f369b6fa24410375e79d0185fbe8d))
* **subagent:** remove provider by key (stale index evicted the wrong section, leaked the timer) + review fixes ([6fe8712](https://github.com/lenow55/hive.nvim/commit/6fe871203d1c908bbe73e669be2602851fc64399))
* **task:** detect API errors via on_completed (core resets chat.status before ChatDone) ([f47a69b](https://github.com/lenow55/hive.nvim/commit/f47a69b5a193db6d0cb6869ba20cf1cd98a4dfe2))
* **task:** fix the naming of LLM role ([b4ae481](https://github.com/lenow55/hive.nvim/commit/b4ae48168d962393ba4ec9155876378a05e7db2c))
* **todo:** correctly close the split viewer ([0f28593](https://github.com/lenow55/hive.nvim/commit/0f285930f460b17d58d37b7e9ba193d23006e868))
* **tools:** adapt to the new changes in develop ([4ff6433](https://github.com/lenow55/hive.nvim/commit/4ff64330a15378a90686ec3b6658a3d7f94c8b45))
* **tools:** fix compatibility layer temporarily since it's still evolving ([9a4c0ee](https://github.com/lenow55/hive.nvim/commit/9a4c0ee7248feb8b8318fad71bf56f253124dede))
* **tools:** fix status highlights ([6aa8c7b](https://github.com/lenow55/hive.nvim/commit/6aa8c7bfafd492c9da6aa45f5d51248b2a8db178))
* use bun instead ([d01eded](https://github.com/lenow55/hive.nvim/commit/d01eded542fef1f904be2d1989e653e85603f30c))

## [2.0.0](https://github.com/bassamsdata/hive.nvim/compare/v1.4.0...v2.0.0) (2026-04-11)


### ⚠ BREAKING CHANGES

* add team tool and new plan workflow, and fix the prun context
* rename the plugin to hive.nvim and fix the docs site
* Add core features, refactor and enhancements after many manual testing
* **tools:** add prune tool

### Features

* activate sessions by default ([d9c4fa7](https://github.com/bassamsdata/hive.nvim/commit/d9c4fa7f45fb04c16b63c5286420aa1c06009e0b))
* Add core features, refactor and enhancements after many manual testing ([b338b22](https://github.com/bassamsdata/hive.nvim/commit/b338b22a74dab68fef3e2f776c0e24edc1992139))
* Add prune UI and fix prune tool for openai repsonses mechanism ([1b66bd0](https://github.com/bassamsdata/hive.nvim/commit/1b66bd08eecb515cc4aa904089f1a209bcbc1ecf))
* Add readme and docs ([5ca0557](https://github.com/bassamsdata/hive.nvim/commit/5ca0557e026ad1cdf3092a19a4b5f8eeb77960bb))
* Add session save and restore module ([8cf7aaf](https://github.com/bassamsdata/hive.nvim/commit/8cf7aafbef3f23eded008bb4b13c349af4026229))
* add some other stuff ([b97cbd4](https://github.com/bassamsdata/hive.nvim/commit/b97cbd4622d73ff565b7fc73401330c476757992))
* add team tool and new plan workflow, and fix the prun context ([1fde341](https://github.com/bassamsdata/hive.nvim/commit/1fde3412238ee4bb1a64bc593dae5ff26c8c69ee))
* **Agent_manager:** Add new Agent Manager UI ([6c03157](https://github.com/bassamsdata/hive.nvim/commit/6c03157ce4810dbe94b1c5bd48b4e1a4cf84f780))
* **chat_UI:** when closing parent chat, also close all child chats ([8d4b5fb](https://github.com/bassamsdata/hive.nvim/commit/8d4b5fb2465698a672007100e560dac42a35746b))
* fix the prune tool and add notification for approval request with ([9b902f0](https://github.com/bassamsdata/hive.nvim/commit/9b902f0eb3df621d70357a0816f5749ee1979cfc))
* more robust and useful info for sesions ([3810336](https://github.com/bassamsdata/hive.nvim/commit/3810336f8b00f0d2f1b997902a54caa7dabc1a85))
* rename the plugin to hive.nvim and fix the docs site ([58ca93e](https://github.com/bassamsdata/hive.nvim/commit/58ca93ecd077628e25cc02affb680d997a938c60))
* **todo:** Add split todo window and enhance the module ([631c3cd](https://github.com/bassamsdata/hive.nvim/commit/631c3cdb5275b7c573384f89b814da3d9f5c8dbd))
* **tools:** add prune tool ([bddd1c1](https://github.com/bassamsdata/hive.nvim/commit/bddd1c186885b0a9c9bb5c7b1b03015d3bc50e3e))
* **toolsUX:** send system notification when Neovim loses focus for ask_user tool ([fdaa438](https://github.com/bassamsdata/hive.nvim/commit/fdaa438e95d06648204bb98c78e625916596cf32))
* update .gitignore ([8acf4c8](https://github.com/bassamsdata/hive.nvim/commit/8acf4c8abd17f12efea70f13ea59f0b11953456e))
* update docs and update files headers ([0a69945](https://github.com/bassamsdata/hive.nvim/commit/0a699453b189bf93e1514b8ba58e939b93448646))


### Bug Fixes

* **agents:** remove old reminders when adding new ones ([1ad123a](https://github.com/bassamsdata/hive.nvim/commit/1ad123a5adce82f1086247ab89453a676d9d35cf))
* **consult:** fix icons and highlights in status ([4470e2e](https://github.com/bassamsdata/hive.nvim/commit/4470e2e24741ac0d3647058c1e5df29dc1f54963))
* fix session snapshot ([9a1cc52](https://github.com/bassamsdata/hive.nvim/commit/9a1cc520113f2afe292b266dd6a48093ea4e6f64))
* fix swarm to be more resilient if something happened to agents ([4af965d](https://github.com/bassamsdata/hive.nvim/commit/4af965d3afd0663dc35668c0133330cffde8f96f))
* make default task agent for smaller LLMs ([c18f9bd](https://github.com/bassamsdata/hive.nvim/commit/c18f9bdaea576e2d1a5b3a3ed7cd1debfb64a47f))
* **skills:** fix markdown ([7412586](https://github.com/bassamsdata/hive.nvim/commit/741258642798021b243e7bf7d5bd8737af702ca8))
* **status:** fix highlights ([e468121](https://github.com/bassamsdata/hive.nvim/commit/e4681214417f369b6fa24410375e79d0185fbe8d))
* **todo:** correctly close the split viewer ([0f28593](https://github.com/bassamsdata/hive.nvim/commit/0f285930f460b17d58d37b7e9ba193d23006e868))
* use bun instead ([d01eded](https://github.com/bassamsdata/hive.nvim/commit/d01eded542fef1f904be2d1989e653e85603f30c))

## [1.4.0](https://github.com/bassamsdata/codecompanion-extra.nvim/compare/v1.3.0...v1.4.0) (2026-02-18)


### Features

* **agents:** add cycle agents keymap and some fixes. ([4dae14c](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/4dae14c498466a0df9bf9c9d2c85fa9ac4ca5c29))
* **ask_user:** ability to hide questions UI and restore it back ([a4c66c0](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/a4c66c0595f3466864864685ec2ded031aa0da6b))
* **cmd_runner:** migrate CC cmd_runner and introduce enhancements ([872998b](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/872998bc81fb9dc4b0df1aeb7e1f29992ab9875b))
* **spinner:** Add interaction CMD to the state ([b7f0f1e](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/b7f0f1e5c39cb914d0d50f51fcf668c0491f9644))


### Bug Fixes

* **ask_user:** fix system prompt and highlights ([3f4d7ec](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/3f4d7ec0db4333a53ee4bcaa6725f2ade7062b9e))
* **list_directory:** fix listing outside CWD ([5aae283](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/5aae283c7f9ac9565be21e0434fe8158cb6abf9d))
* **lua_workflow:** delete the file corrupting `lazydev` plugin ([b02ca96](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/b02ca9640d8ff5f3e6fe2e87dc181c7b072b2f6d))
* **tools:** adapt to the new changes in develop ([4ff6433](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/4ff64330a15378a90686ec3b6658a3d7f94c8b45))
* **tools:** fix compatibility layer temporarily since it's still evolving ([9a4c0ee](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/9a4c0ee7248feb8b8318fad71bf56f253124dede))
* **tools:** fix status highlights ([6aa8c7b](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/6aa8c7bfafd492c9da6aa45f5d51248b2a8db178))

## [1.3.0](https://github.com/bassamsdata/codecompanion-extra.nvim/compare/v1.2.0...v1.3.0) (2026-02-12)


### Features

* **agents:** add more agents and enhance prompts ([f55a4cc](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/f55a4cc9d550492ac4f96f9d81d93e9c4bba3b03))
* **agents:** continue refactor agents tool foundation and add consult tool ([af1c2d7](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/af1c2d78dfeb892211e839e0885870f22b6c3123))
* **list_directory:** add hidden option to exclude hidden entries by default ([3a8cfdd](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/3a8cfdd3d2fe0f78ff2d77724dcf4a1ee34af22f))
* **notification:** Add system notification module ([78e6ef6](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/78e6ef6f67d702d5c96a9a0b6db93e5fd42a4b7f))
* **skills:** improve wording to encourage LLM to use skills ([c07b013](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/c07b013a201337eb782f7be9888363b4a19bc0e8))
* **skils:** improve teh wording and system ([08638a3](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/08638a354b8a09563c3444586bee11c8030d852d))
* **state:** Add inline state ([792d8dc](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/792d8dc5d565e8d937f5c2c13730afd2e80864e1))
* **state:** refactor spinner and add state‑management foundation ([5c14978](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/5c1497803a888edebde29334fa353b92f281e456))
* **task:** convert the module to OOP for better state handling ([c3aedad](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/c3aedadcacde70826f7f545ec8f95c0c17700416))
* **todo:** Add new todo tool for task management ([c1b6f44](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/c1b6f44f80787e5b27a09e36025ad76bead943ae))
* **todo:** Add viewer and enhance the todo tool functionality ([baacbe5](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/baacbe564e17cb55ff5be6a34a74f82fe02ad6d9))
* **todo:** integrate todo in the system ([77a4121](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/77a4121f8cae7c9cd6a9baa41ae4c61907688fe5))
* **tools:** Adapt to the new Codeocmpanion API chnages ([57c7178](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/57c717864784e1e7263e6d1332c11fc8582e79e9))
* **tools:** add compat module for compatibility with new and old API ([c74950a](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/c74950a919e865b7c717273c44e398425c7566a8))
* **tools:** expose consult and cleanup todo tools after chat closed ([b82c34e](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/b82c34e8bf7aaae3b3a5041e6ab4f5e770c36bed))
* **UI:** add system notification for MacOS and Linux ([98e75a0](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/98e75a0e878fba2d90c1ace63dc7c71546888dec))
* **UI:** add the config option for scroll ([6cefc3b](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/6cefc3b1eba4977ddc724b63c2de69ae337d30e6))
* **UI:** center the buffer when agent tools start showing status. ([5264e86](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/5264e8625d07956b7db73b86bb3c354e53285998))
* **workflow:** adding workflow for test codeocmpanion internal API ([018346d](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/018346d40184dca3ca5c5f39e18349574ef37c86))


### Bug Fixes

* **agents:** properly update the agent session name- fix winbar ([7b2b153](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/7b2b15326a6bf4e5a20385779a72cef2ff0d61a5))
* **ask_user:** fix how the context window appears ([65dec03](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/65dec03f4b16f4d61accbfb529e6a8763d219983))
* **docs:** fix help message ([02178eb](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/02178ebe9ac3b24abede5e7b05333793ec650b64))
* **state:** wip ([3ca9620](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/3ca9620c17fdb0bee8579f70b07e4b46647b7e26))
* **state:** wip - fixing state with tool gaps for confirm() fn ([0c88f97](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/0c88f97e8c72de5e3bf581434ca59ff2fc075d18))
* **task:** fix the naming of LLM role ([b4ae481](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/b4ae48168d962393ba4ec9155876378a05e7db2c))

## [1.2.0](https://github.com/bassamsdata/codecompanion-extra.nvim/compare/v1.1.0...v1.2.0) (2026-01-30)


### Features

* add task tool to orchestrate the sub-agent system ([b393ddc](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/b393ddcb6aca53032e6fc314d1f5bc65165973d2))
* **agents:** move from modes to agents-subagents system ([984eedc](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/984eedcb2ab64b2f3483ae004d5d5d494f0e7aed))
* **ask_user:** add ask_user tool for interactions questions from LLM ([692827c](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/692827c1545ffe8ab739425ca6793e23cd09524e))
* **config:** add config file ([99d0f78](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/99d0f78e9518ab75158815d66df6eae93f3711b1))
* **list_directory:** add tool to list directory contents ([0153815](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/0153815e824d192f243545a2467777091ff3f022))
* **mode:** Add 2 builtin autonomous agents and way to extend ([0de82ad](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/0de82adc4c31ca968251ce349a346632b460d175))
* **plugin:** Add main plugin file to be loaded via commands ([413737c](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/413737ca276944a6ea01cb3bac7e53c9ca94d4b3))
* **skills:** add new neovim tag help skill ([375faf0](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/375faf026a41c96b241a5393376c468af5898768))
* **skills:** add skills mechanism and tool for agentskills.io method ([514c773](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/514c773e521b67ce00e4fffd49e40498cc43c3a9))
* **task:** enahnce the task tool massively ([c20cd5f](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/c20cd5f7fc078c236c305bedb99c6b551f995efc))

## [1.1.0](https://github.com/bassamsdata/codecompanion-extra.nvim/compare/v1.0.0...v1.1.0) (2026-01-14)


### Features

* **adaptes:** move my adapters to the plugin from my config ([004650d](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/004650dd4fc811b677a64f59b6a36fab5d34888f))

## 1.0.0 (2026-01-13)


### Features

* **core:** add the main init file ([2d17a52](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/2d17a52bcc23b7c28ef5e051767c5d70e37ebc20))
* **initial:** extract spinner from config to dedicated plugin ([34862bc](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/34862bc030cd3abd627111939181c1d46f0ef62a))
* **tools:** move main module and get_diagnostic tool from my config ([cde7f8f](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/cde7f8fc6ea620aaae2f2a5fa9a1385ec5c2a130))
* **workflow:** Add stylua code config file ([8d11347](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/8d1134705a4d5f3b99217d5adf03a44382734ffd))
* **workflows:** adding github release workflow and makefile ([01935fb](https://github.com/bassamsdata/codecompanion-extra.nvim/commit/01935fb0da0a8c29e5153f7f0ea9e7960b0952e0))
