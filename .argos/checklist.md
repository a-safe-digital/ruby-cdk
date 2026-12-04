# Argos checklist — ruby-cdk

`correctness` and `security` go with every file, together with the house rules of `CLAUDE.md`.

### correctness. Correctness, logic and edge cases

- nil / empty / missing inputs; `fetch` without a default; `[0]` on a possibly empty array; `dig` on a non-Hash
- off-by-one and boundary errors; inverted conditions; wrong variable; copy-paste errors
- silent failures: bare `rescue`, `rescue nil`, swallowed exceptions, fallbacks that hide a real defect
- boolean/zero-truthy traps (`||` where `false` or `0` is meaningful)
- mutation of shared or frozen state; class-level state leaking between apps, tests or commands
- PR-description claims the diff does not actually back

### security. AWS safety, credentials and supply chain

- no secrets, session tokens or credentials committed, printed or logged; account IDs are identifiers, not secrets
- no Node, jsii, npm or npx in the toolchain, and no subprocess/shell escape from `lib/`
- AWS is reached only through the AWS SDK for Ruby; tests and probes use stub credentials and an explicit region
- S3 operations name the expected bucket owner; a foreign bucket stops the operation
- synthesis never calls AWS and never reads the ambient credential chain
- safe defaults stay intact: change sets, retained stateful resources, non-interactive `--yes` rules, account checks

### cli. Command line and context

- options work before and after the command, including repeatable `-c/--context KEY=VALUE`
- values split on the first `=` only; blank keys, missing `=`, and duplicates are rejected clearly
- command context overrides app context without mutating the app-loading window for the next build
- errors use the CLI's exit-code contract and never print credentials
- new flags are documented and covered by tests

### core. Tree, IDs and app/context model

- logical IDs and stack names stay valid, stable and deterministic
- explicit export names are non-empty and are used verbatim; `export: true` keeps the generated name
- no cross-app or cross-command leakage through class-level state; `App.reset!` restores it
- construct/component boundaries are respected: no umbrella requires, no new dependency without its contract

### synth. Serialization, validation and determinism

- output is byte-identical across runs, hash seeds and machines; no time, randomness or host-derived values
- serializer ordering and section/attribute order follow the contract
- validation rules V1-V23 keep their documented behavior; unknown types are not silently accepted in strict mode
- templates contain only plain JSON values; `nil` is omitted where the contract says so

### constructs. CDK constructs and parity

- behavior matches the CDK source it ports, or the difference is documented in architecture section 21
- logical IDs, default properties, removal policies and IAM grants match the ported CDK tests
- ported test files keep their origin header and parity counts

### deploy. Deploy, diff, import, drift and bootstrap

- change sets are shown before execution; `--yes` and non-interactive behavior fail closed
- account/region/role checks happen before any write; a stack with `env` cannot deploy elsewhere
- destructive operations (destroy, import, hotswap, rollback) keep their confirmation and safety rules
- IAM capability changes and broadening permissions are surfaced, not hidden
- the bootstrap bucket is created with its documented encryption, TLS, ownership and retention rules

### assets. Asset staging and hashing

- hashes are deterministic and change when any staged byte changes; no timestamps or host paths leak in
- symlinks, path traversal and files outside the asset root are handled safely
- exclude globs are honored and cannot drop files silently outside the documented defaults
- uploads use the expected bucket owner and the stack's concrete env

### tests. Tests and evidence

- new behavior has a test that proves it; a test that compares a value with itself proves nothing
- tests never need real AWS credentials; the AWS environment is scrubbed
- ported CDK tests keep their origin path, commit, license and parity line
- coverage, determinism, purity and parity gates are not weakened to make a change pass

### ci. CI, packaging and release

- workflows use least-privilege `permissions`; actions are pinned; secrets are never echoed
- untrusted event fields (PR title/body/branch) are never interpolated into `run:` scripts
- gem contents, executable entry points and dependency changes are intentional and documented
- no generated output (`cdk.out/`, `coverage/`, `pkg/`, `sorbet/cache/`) is committed