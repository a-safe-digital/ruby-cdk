# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.4.0] - 2026-12-30

### Added

- **Context from the command line, `-c/--context KEY=VALUE`.** Global and
  repeatable, before or after any command. Only the first `=` separates the
  key; an entry without one, a blank key or a key given twice is a usage
  error. The app reads the merged values with `App#context`, a frozen Hash
  with String keys, and `App#try_get_context`, which takes a String or a
  Symbol. `App.new(context:)` is the base and the command line wins over it.
  This is not the lookup cache: `cdk.context.json` stays with
  `RubyCdk::Context`.
- **Exact export names.** `output(id, value:, export: "name")` and
  `export(id, value:, name: "name")` write `Export.Name` as given, and an
  import of that name in another stack counts for the manifest's dependency
  order. `export: true` keeps the generated `stack_name-id`; `export: nil` is
  now accepted and, like `false`, exports nothing.

### Changed

- **The vendored schema model follows AWS to resource specification 275.0.0.**
  2,193 resource types, 32 more than in 0.3.0 and none removed;
  `AWS::DSQL::Stream`, `AWS::DynamoDB::Backup` and `AWS::Lambda::Layer` are
  among the new ones. The `schema_version` of every `manifest.json` changes
  with it.

### Security

- **`rubyzip` 3.10.0 in the lockfile.** 3.9.0 is the first release that fixes
  GHSA-fmhr-2h97-2qjq: `Entry#get_input_stream`, which reads the provider
  schema zip of AWS here, ignored `validate_entry_sizes`. The gemspec keeps
  `~> 3.0`, so an application picks the fixed release up with
  `bundle update rubyzip`.

## [0.3.0] - 2026-12-01

### Added

- **The Route 53 hosted zone and its record sets.** `Route53::HostedZone`
  writes the `AWS::Route53::HostedZone` as the CDK's HostedZone does
  (aws-route53/lib/hosted-zone.ts, read at
  c070afb54b9e4dbddd52a85a21077fe970354985): the zone name validated by
  Route 53's rules and given the trailing dot when it lacks one,
  `comment:` in `HostedZoneConfig`, `query_logs_log_group_arn:` in
  `QueryLoggingConfig`, and, with `vpcs:`, the `VPCs` pairs that make the
  zone private — each entry a created or looked-up `EC2::Vpc`, a
  `{ vpc_id:, region: }` Hash or a bare id, with the region the VPC's own
  stack names or the stack's `AWS::Region` reference
  (hosted-zone.ts:287-290). The record sets are the CDK's standalone
  classes, `Route53::RecordSet` and the A, AAAA, CNAME, TXT, SRV, CAA,
  Amazon CAA, MX and NS records, each built with the zone as its scope and
  writing its `AWS::Route53::RecordSet` under the zone's namespace, the
  record name qualified against the zone name (util.ts:42-55) and the CDK's
  default ttl of 1800 seconds. `HostedZone.from_hosted_zone_attributes(
  zone_id:, zone_name:)` is the import that answers the id, the name and
  the ARN, synthesizes nothing, and is the shape the hosted-zone lookup
  will one day fill on the D-022 machinery. Not carried: the delegation
  grant and the cross-account delegation pieces (the Grant here carries no
  conditions and this tool has no custom resources), DNSSEC and the key
  signing key, the alias-record target classes, the record routing
  policies, and the PublicHostedZone and PrivateHostedZone classes beside
  the base one. 24 of the origins' 97 cases are ported
  (test/cdk/constructs/hosted_zone_test.rb: hosted-zone.test.ts,
  record-set.test.ts).
- **`ruby-cdk drift [STACK...]` — stack drift detection against
  CloudFormation.** Starts drift detection (`DetectStackDrift`), polls status
  to completion (`DescribeStackDriftDetectionStatus`, 2 s interval, 5 min
  limit), and reads every page of resource drifts
  (`DescribeStackResourceDrifts`, never truncating across `NextToken`), matching
  the CDK's drift action (`packages/@aws-cdk/toolkit-lib/lib/api/drift/drift.ts`,
  `drift-formatter.ts`, `toolkit.ts:465-535`, and `packages/aws-cdk/lib/cli/cdk-toolkit.ts:654-661`,
  read at `f7c9dca95f440a076c2abd61b66b984624b8548e`). Reports modified
  resources with property-level diffs, deleted resources, and — under
  `--verbose` — in-sync and unchecked resources (resources in the synthesized
  template with no drift record or `UNKNOWN` status), ignoring
  `AWS::CDK::Metadata`. Exits 0 unless `--fail` is passed and at least one
  resource drifted (`MODIFIED` or `DELETED`). Uses deploy/diff stack selection
  (`--all`, `-e/--exclusively`), prints human text on standard error, and under
  `--json` emits one structured JSON object per stack on standard output. The
  CDK's three drift test suites are ported (`test/cdk/cli/drift_test.rb`: 35
  cases in the origins, 33 ported).
- **`ruby-cdk watch`, the CDK's development loop** (read at
  f7c9dca95f440a076c2abd61b66b984624b8548e, cdk-toolkit.ts:828-903 and
  toolkit-lib toolkit.ts:1283-1467). One synthesis and deploy up front —
  reusing the startup synthesis, as the CDK reuses its startup assembly —
  then the watched files are polled, and every change synthesizes and deploys
  again, hotswapping by default (the CDK's `determineHotswapMode` with watch:
  true: neither flag is HOTSWAP_ONLY, `--no-hotswap` is FULL_DEPLOYMENT,
  `--hotswap-fallback` is FALL_BACK, the pair is refused). The inner deploy
  goes through the same engine, clients and options as `deploy`, and never
  asks: `yes: true`, the CDK's `RequireApproval.NEVER`
  (cdk-toolkit.ts:1533). What is watched is the app file and every asset
  source directory the manifest records, the synthesis out directory and
  hidden files left out — the two exclusions the CDK always adds itself
  (toolkit.ts:1335, 1338) — re-derived after every synthesis, so an asset an
  edit adds joins the watched set. A failing deploy and an app file broken
  mid-edit are reported and watched through (the CDK's `invokeSafe`,
  toolkit.ts:1384-1396, and `invokeDeployFromWatch`'s catch,
  cdk-toolkit.ts:1546-1549); only the startup synthesis and the option checks
  are fatal. A change the fast path refuses is reported and ignored, and the
  loop goes on. The lines are the CDK's own, with this tool's command named:
  the observed files (cdk-toolkit.ts:891), the first deploy ("Triggering
  initial 'cdk deploy'", 883), a detected change with its type — add, change,
  unlink (893) — and the queued deploy for changes that arrived during one
  ("Detected file changes during deployment. Invoking 'cdk deploy' again",
  856). Two things are this tool's own, recorded here: the loop polls mtimes
  in process, starting no watcher and no process (architecture section 8),
  where the CDK's watcher is chokidar, event driven — so `--interval
  SECONDS` (default 1) is a flag of ours, one the CDK does not take; and the
  CDK's include/exclude globs from cdk.json have nothing to live in here, so
  the file set is the derivation above. 21 tests, in process, with the sleep
  faked and the changes scripted into temporary directories
  (test/unit/cli/watch_test.rb).
- **`ruby-cdk import STACK` — existing resources under a stack, the CDK's
  command.** The resources of the synthesized template the deployed stack
  does not hold are the import candidates (the CDK's
  `discoverImportableResources`, importer.ts:247-282, read at
  f7c9dca95f440a076c2abd61b66b984624b8548e); each candidate is asked for the
  properties that identify it — a set the template's literals already
  satisfy as a yes-or-no question, otherwise one line per property, compound
  sets named `HostedZoneId+Name` — or read from `--resource-mapping PATH` /
  `--resource-mapping-inline JSON` (the CDK's mapping forms;
  `--record-resource-mapping PATH` writes what was collected and imports
  nothing). Without a terminal and without a mapping the command refuses, in
  the CDK's words. Updates and deletes found beside the additions are said
  and asked about ("Perform import?"), `--force` importing without the
  question. The engine's `Deployer#import` runs it as one change set of type
  IMPORT carrying `ResourcesToImport` — logical id, type from the template,
  the identifier properties; never a bare physical id, which is what AWS's
  `ResourceToImport` is (importer.ts:448-454) — its template the deployed
  one with the additions in it, `DeletionPolicy: Retain` added where none is
  (importer.ts:306-324, 522-531), the stack's parameters going back as
  `UsePreviousValue`, executed and followed like a deploy's, with §14's exit
  codes and the outputs afterwards; the post-import lines are the CDK's, the
  "Finish with a `ruby-cdk deploy` now?" question included. The port gained
  two things for it: `create_change_set` takes `resources_to_import` (the
  adapter sends the request's field; the fake records it, an execution puts
  the resources on the fake stack, and `describe_change_set` answers
  `Import` actions with their logical ids), and
  `resource_identifier_summaries(template)` asks `GetTemplateSummary` for
  the property sets an existing resource of each type is identified by; the
  Output port gained `request(question)`, the free-form question the typed
  identifiers go through. The other flags are the CDK's that fit:
  `--change-set-name`, `--no-execute`, `--notification-arns`. The origin's
  import cases are ported (test/cdk/cli/import_test.rb: 20 in the three
  origins, 18 ported; the migrate path and the stack-level notification-ARN
  merge have no counterpart here).
- **The three change-set options the architecture listed as not in this
  version, and the template URL.** `deploy --notification-arns ARN[,ARN]`
  sends the SNS topics as `NotificationARNs` on the change set and the direct
  update alike, validated per ARN as the CDK validates them
  (`validateSnsTopicArn`, util/cloudformation.ts:11-20, read at
  f7c9dca95f440a076c2abd61b66b984624b8548e) before any client is built;
  `deploy --rollback-trigger-alarm-arns ARN[,ARN]` and
  `--monitoring-time-minutes N` — the CDK's rollback triggers, which the
  pinned CLI does carry (parse-command-line-arguments.ts:521-532), with its
  `none` clearing, its five-alarms and 0-to-180-minutes bounds, and
  `RollbackConfiguration` on the same two requests;
  `deploy --import-existing-resources` sends `ImportExistingResources` on
  every change set, as the CDK names the field there and nowhere else
  (deploy-stack.ts:640). When the notification ARNs or the rollback
  configuration are the deployed ones and nothing else differs, the deploy is
  skipped, as the CDK's skip rule decides (deploy-stack.ts:992-994,
  1079-1089). The origin's eight cases are ported
  (test/cdk/cli/deploy_stack_test.rb: 120 in the origin, 49 ported).
- **A template too large for a request goes to the bucket by the URL the
  object-store port answers.** The port gains `object_url`, and the adapter
  derives the answer from the S3 client's own region and endpoint
  configuration — the CDK's shape (the endpoint origin, then bucket and key,
  template-body-parameter.ts `restUrlFromManifest`), so another partition
  shows in the host and an overridden endpoint (AWS_ENDPOINT_URL_S3,
  AWS_ENDPOINT_URL — the emulator scenario) names itself. Until now the URL
  was written by hand in the commercial partition's virtual-hosted shape,
  an assumption recorded in architecture section 8; it is gone.

### Fixed

- **`diff --fail-on=broadening` now counts security-group rule additions and
  the IAM Identity Center additions the CDK counts.** The security view read
  only the policy documents and the managed policy attachments, so a rule
  added to a group's lists, a new `AWS::EC2::SecurityGroupIngress` or
  `AWS::EC2::SecurityGroupEgress` resource, and a new `AWS::SSO::PermissionSet`,
  `AWS::SSO::Assignment` or
  `AWS::SSO::InstanceAccessControlAttributeConfiguration`, made none of it:
  no exit 1, no stack counted under `--security-only`, no row in the view.
  They now carry the same weight as in the CDK's `permissionsBroadened`
  (diff/types.ts:125-127, iam-changes.ts:75-82, security-group-changes.ts:95-98,
  read at f7c9dca95f440a076c2abd61b66b984624b8548e), with its "Security Group
  Changes" and "IAM Identity Center Changes" tables beside the IAM ones, and
  the additions and removals in `--json`. A rule taken away is a security
  change that is not a broadening, as there. The CDK's broadening and
  security-group cases are ported (test/cdk/diff/diff_template_test.rb, three
  origins now: 41 cases, 36 ported).
- **The function construct validates the name and the description as the CDK
  does** (`function.ts:1009-1022`): a literal name over 64 characters or with
  characters outside letters, numbers, hyphens and underscores is refused at
  construction, as is a description over 256. Until now only the String type
  was checked.

### Added

- **`EC2::Vpc.from_lookup` and `ruby-cdk lookup` — the context providers of
  decision D-022.** A lookup is a command, never a side effect of synth:
  `EC2::Vpc.from_lookup(stack, "Net", vpc_id: "vpc-…")` (optionally `tags:`,
  String or Symbol names and values) reads its answer from
  `cdk.context.json` beside the app file, and on a cache miss refuses with
  the command that answers it — synthesis calls no AWS and reads nothing
  else. `ruby-cdk lookup` synthesizes the app once with the cache as it is,
  answers every query the cache does not hold — the VPC named by the id, or
  a tags-only query that must match exactly one VPC, through the EC2 API
  (`describe_vpcs`, `describe_subnets`, `describe_route_tables`) for the
  stack's account and region, the credentials checked against the query's
  environment as a deploy into an `env` is — writes each answer into the
  cache as soon as it is read, and synthesizes again until the app comes
  whole. The looked-up VPC is the CDK's `LookedUpVpc`
  (vpc.ts:2745-2820 at the pinned commit): it synthesizes no resources, and
  what it answers — the vpc id and CIDR, the zone names, the subnet ids
  grouped by reachability type public/private/isolated — are literals, so
  what consumes the VPC writes the ids directly, with no `Fn::GetAtt` and
  no `Fn::ImportValue`. The query needs the stack's concrete `env`, as the
  CDK needs a concrete account and region for a context lookup
  (context-provider.ts:167-172). The cache file is one JSON object whose
  keys carry the provider, the account and the region the answer is valid
  for and the query's arguments (sorted, colons quoted as the CDK's keys
  are), so the same query always hits, a wrong-environment read is
  impossible, and two machines with the same answers hold the same bytes;
  it carries no timestamp, and it is committed. `aws-sdk-ec2` joins the
  runtime gems — the fifth (D-012, owner-delegated), loaded only by the
  lookup command, so `synth` never loads the AWS SDK and a deploy never
  loads the EC2 gem.
- **`SSM::Parameter.from_lookup` — the second context provider, on the
  machinery of D-022.** `SSM::Parameter.from_lookup(stack, "Pwd",
  name: "/app/db-password")` reads an existing parameter's answer from
  `cdk.context.json` beside the app file and answers literals — the value,
  the type as AWS reads it (`String`, `StringList`), and the parameter's
  name — synthesizing no resource, because the parameter exists: a consumer
  writes the value literally, the way a consumer of a looked-up VPC writes
  its ids. On a cache miss, synthesis refuses with the command to run. The
  CDK's origin is `StringParameter.valueFromLookup` (parameter.ts:637-661 at
  the pinned commit), whose provider makes one call — `ssm get_parameter`
  with the Name and no WithDecryption (toolkit-lib ssm-parameters.ts) — and
  that is the one call the lookup command makes, through the new SSM adapter
  beside the EC2 one. A parameter that is not there is a refusal naming what
  is checkable (the name, the profile, the region); a SecureString is
  refused — read without decryption, as the CDK's provider reads it, the
  answer is a per-call KMS ciphertext, which the committed cache must not
  carry, and the dynamic reference `{{resolve:ssm-secure:…}}` reads the
  value at deploy time. The CDK's `defaultValue` (its
  `dummy-value-for-…` dummy) and `additionalCacheKey` are not carried: a
  parameter that is not there stops the synthesis, and the cache key carries
  the whole query already. `aws-sdk-ssm` joins the runtime gems — the sixth
  (D-012, owner-delegated), dragging nothing new (aws-sdk-core and aws-sigv4
  only), loaded only by the lookup command like the EC2 gem.
- **`EC2::Vpc`, the defaults slice.** The CDK's Vpc (aws-ec2/lib/vpc.ts,
  read at the pinned commit) for its default behaviour: an
  `AWS::EC2::VPC` with `CidrBlock` 10.0.0.0/16, DNS support and DNS
  hostnames on; an `AWS::EC2::InternetGateway` and its
  `AWS::EC2::VPCGatewayAttachment` when any subnet can reach the internet;
  one public and one private subnet per availability zone (one public and
  one isolated when `nat_gateways: 0`), each with its `AWS::EC2::RouteTable`
  and `AWS::EC2::SubnetRouteTableAssociation`; a public subnet's
  `0.0.0.0/0` route to the gateway, dependent on the attachment; and an
  `AWS::EC2::NatGateway` with its `AWS::EC2::EIP` in every public subnet —
  one per zone unless `nat_gateways:` lowers the count — with every private
  subnet routed to the gateway of its own zone, falling back round-robin.
  Options: `cidr:`, `max_azs:`, `availability_zones:`, `dns_support:`,
  `dns_hostnames:`, `default_instance_tenancy:`, `subnet_configuration:`
  (the CDK's SubnetConfiguration: `name`, `subnet_type`, `cidr_mask`,
  `reserved`, `map_public_ip_on_launch`), `nat_gateways:` and
  `nat_gateway_subnets:`. The zone names, when none are given, are the
  three the CDK's synthesis writes when its context cache is empty
  (`dummy1a`, `dummy1b`, `dummy1c`); the created path reads no context, so
  `availability_zones:` is the way to write real ones, and `from_lookup`
  (below) is the way to take an existing VPC's. The CIDR carving is
  the CDK's network-util port: configurations with a `cidr_mask` carve in
  order, the rest share what is left (a /19 each for the default). Accessors:
  `vpc_id`, `vpc_arn`, `vpc_cidr_block`, `vpc_default_network_acl`,
  `vpc_default_security_group`, `internet_gateway_id`,
  `public_subnet_ids`, `private_subnet_ids`, `isolated_subnet_ids`,
  `azs`, `dns_support_enabled`, `dns_hostnames_enabled`.
  `restrict_default_security_group: true` is refused — the CDK writes a
  Lambda-backed custom resource for it, and this tool has no custom
  resources; `false` is accepted and is the behaviour here. The CDK's own
  defaults-and-subnetting cases are ported
  (`test/cdk/constructs/vpc_test.rb`: 199 cases at the pinned commit,
  45 ported).

## [0.2.0] - 2026-11-30

### Added

- **The `api` example.** The Wave 8 constructs in one stack, in the shape
  of the sandbox app that deployed and answered 200 on 2026-11-27: a
  function behind an `ApiGateway::RestApi` proxy and an `Events::Rule`
  schedule, with an `SQS::Queue`, an `SNS::Topic` and an `SSM::Parameter`
  granted to its role and a `SecretsManager::Secret` reference in its
  environment. The REST API's methods are authorized with IAM
  (`authorization: :aws_iam`, the CDK's `defaultMethodOptions` at the
  pinned commit), so the example passes `RC-APIGW-001` with no
  suppression. It is the fourth example under the cross-seed determinism
  gate and the nag rules: its template is committed under
  `test/fixtures/templates/api/`, the first fixture to carry the two
  `AWS::Lambda::Permission` resources a service principal needs, for
  `apigateway.amazonaws.com` and `events.amazonaws.com`.
- **`diff --fail-on`.** The CDK's table of what a diff fails on, read at
  f7c9dca95f440a076c2abd61b66b984624b8548e: `--fail-on=any-change` exits 1
  when a stack differs, `broadening` when a stack's changes broaden
  permissions, `destructive` when a change replaces, destroys or orphans a
  resource, and `never` never does; without the option the command exits 0
  either way, as before. `--fail` is the CDK's alias for `any-change` and
  `--no-fail` for `never`, and neither goes with `--fail-on`: a usage error in
  the CDK's words. Under `--fail-on=destructive` the CDK's list follows the
  closing line, one line per change (`Stack: Type LogicalId will be
  replaced`, `will be destroyed` or `will be orphaned`), and `--json` gains
  `destructive_changes` per stack. The CDK's own cases are ported: the two
  `--fail-on` describes of its diff command tests
  (`test/cdk/diff/commands_diff_test.rb`, whose count now includes its two
  test.each tables: 61 cases, 25 ported) and its `diff --fail-on` option tests
  (`test/cdk/cli/diff_options_test.rb`: 19 cases, 9 ported). Parity now
  1,850 cases, 543 ported.
- **`deploy --previous-parameters` / `--no-previous-parameters`.** The CDK's
  flag of that name (`usePreviousParameters` is what it hands to its
  toolkit), on by default: a parameter that is not named again keeps the
  value the stack was last deployed with, sent as `UsePreviousValue`. With
  `--no-previous-parameters` every parameter is resolved from `--parameters`
  and the template's default alone, and one with neither must be named on
  every deploy. The change-set path and the hotswap fast path send the same
  list. The CDK's five parameter cases of deploy-stack.test.ts are ported as
  the origin has them (`test/cdk/cli/deploy_stack_test.rb`: 120 cases at
  f7c9dca, 42 ported).
- **`KMS::Key`, and customer-managed encryption on the stateful constructs.**
  `RubyCdk::KMS::Key` is the CDK's Key (aws-kms/lib/key.ts, read at the
  pinned commit): an `AWS::KMS::Key` with the CDK's default key policy — one
  statement delegating the account's IAM through `kms:*` — replaced by
  `policy:` when statements are given and extended by
  `add_to_resource_policy`; `description`, `enabled`, `enable_key_rotation`,
  `rotation_period`, `pending_window`, `key_spec`, `key_usage`,
  `multi_region`, `admins:` and an `alias_name:` (an `AWS::KMS::Alias`, more
  through `add_alias`); and the CDK's grants — `grant_encrypt_decrypt`,
  `grant_decrypt`, `grant_encrypt`, the sign, verify and MAC ones,
  `grant_admin` and `grant` — each a statement on the key's ARN in the
  principal's own policy. Every construct that takes a key takes a
  `KMS::Key`, the ARN of a key that exists, or an intrinsic. `S3::Bucket`
  gains `encryption: :kms` with `encryption_key:` (a key is created under the
  bucket when none is given, and a key with no `encryption:` implies KMS),
  and `grant_read` / `grant_read_write` add the key's actions. `SQS::Queue`
  gains `encryption:` (`:unencrypted`, `:kms_managed`, `:kms`,
  `:sqs_managed`), `encryption_master_key:` and `data_key_reuse:`, and its
  consume and send grants add the key's actions; a key given over another
  mode is refused, naming `encryption: :kms`, where the CDK switches the mode
  and annotates a warning. `SNS::Topic` gains `master_key:`, and publish adds
  the key's actions. `DynamoDB::Table` gains `encryption:` (`:default`,
  `:aws_managed`, `:customer_managed`) and `encryption_key:`, and its read,
  read-write and full-access grants add the key's actions. No default
  changed. The CDK's own cases are ported: `key.test.ts` (80 of 112) in
  `test/cdk/constructs/kms_key_test.rb`, and the encryption and key-grant
  cases of the other four in their files, whose headers now count the
  deprecated, skipped and tabulated cases of their origins (bucket 243, not
  200; queue 65, not 59; topic 60, not 54; table 187, not 166). Parity now
  2,007 cases, 627 ported.
- **`deploy --hotswap` and `--hotswap-fallback`.** The CDK's
  development-loop fast path: the deploy is diffed against the deployed
  template, and when every change is a Lambda function's code (an asset's S3
  location, `S3ObjectVersion`, or inline `ZipFile`) or in-place configuration
  (`Handler`, `Runtime`, `MemorySize`, `Timeout`, `Environment`,
  `Description`), one direct `UpdateStack` applies it — no change set — with
  the CDK's own reporting lines and the same approval question a change-set
  deploy asks. Anything else is refused by the fast path: `--hotswap-fallback`
  hands the whole deploy to the change set (the CDK's `FALL_BACK` mode);
  `--hotswap` reports what it refused and applies nothing (`HOTSWAP_ONLY`);
  both flags together are refused. `--json` gains a `hotswap` object per
  stack: the mode, whether the change set took over, the swapped functions,
  and the refused changes with their reasons. Change sets remain the default;
  the two flags print the CDK's drift warning. The CDK's lambda hotswap
  scenarios are ported (`test/cdk/cli/hotswap_test.rb`; parity now 1,819
  cases, 518 ported), with the apply-path differences recorded where this
  tool goes through CloudFormation instead of the Lambda API.
- **Four more curated constructs.** `SSM::Parameter` (String and StringList,
  the CDK's grants, SecureString refused with the KMS reason), a
  `SecretsManager::Secret` reference by name (partial ARN as one `Fn::Sub`,
  the `{{resolve:secretsmanager:...}}` value), `Events::Rule` with
  `Schedule` and pattern merging, and `ApiGateway::RestApi` with a Lambda
  proxy (`{proxy+}`, ANY, a prod stage, the CDK's method-set hash on the
  Deployment). Parity now 1,755 cases, 485 ported.
- **The resource policies a service principal needs.**
  `Function#add_permission` writes the `AWS::Lambda::Permission` of the CDK
  on a function's resource policy. `ApiGateway::RestApi` writes it for
  `apigateway.amazonaws.com` and `Events::Rule#add_target` for
  `events.amazonaws.com`, each scoped by its source ARN, so an endpoint and
  a scheduled rule reach a function with no permission added by hand.

### Fixed

- **Every update of an existing stack through a change set failed against
  AWS**, with `ChangeSetNotFound`. Before creating its change set the engine
  deletes an earlier one of the same name and waits for it to be gone, and it
  took as gone only an error whose message said "not found". AWS answers
  `ChangeSetNotFound` — "ChangeSet [name] does not exist" — for a change set
  that was never created, which is every ordinary update. The scripted fake
  had answered a status, so every test was green. The port now raises the
  typed `RubyCdk::ChangeSetNotFound` for AWS's answer and the engine takes
  the class. Found on 2026-11-29, on the first update ever run against a
  real stack; 0.1.0 carries the defect.

### Changed

- **A parameter's deployed value comes before its template's default.** With
  `--previous-parameters` (the default) the engine follows the CDK's
  ParameterValues (cfn-api.ts:613-641 at the commit above): a value that is
  given, then the one the stack has, sent as `UsePreviousValue`, then the
  template's default, which is not sent. It read the default first, so a
  stack deployed with another value than a parameter's default was never
  recognised as unchanged, and each of its redeploys asked CloudFormation for
  a change set that had nothing in it.

### Fixed

- `diff --security-only` counted a stack for the closing line and for `--fail`
  whenever it had a security change. The CDK counts it only when the changes
  broaden permissions (cdk-toolkit.ts:331-336 and 401-406), and so does the
  command now.

## [0.1.0] - 2026-11-27

### Added

- **Synthesis.** `RubyCdk::App`/`Stack`/`Construct`: Ruby objects synthesize
  byte-identical CloudFormation templates (serialization contract, two-space
  indent, written only when the bytes changed). `Fn` carries the CDK's
  functions (`cfn-fn.ts`), with `AWS::LanguageExtensions` declared
  automatically where AWS requires it. Safe defaults per resource type from
  the CDK's own retained list (`RetainExceptOnCreate`/`Retain`/`Snapshot`).
- **Validation before deploy.** A vendored model of 2,154 AWS resource types,
  rebuilt weekly from the two sources AWS publishes (`rake spec:update`),
  loaded in tens of milliseconds. The normalizer resolves `snake_case` keys
  to CloudFormation's names, and rules V1–V23 find what CloudFormation would
  reject — measured against a corpus of 400 templates the CDK itself
  synthesized, with zero errors and zero unexplained warnings. The commands:
  `validate`, `synth --no-validate`, `--strict-types`.
- **Deployment.** Deploy and destroy through change sets only, with the six
  stack states, the account rule (an `env` deploys and destroys only there;
  an unattended deploy names its account), the skip rule (unchanged template,
  parameters and tags mean nothing to do), events streamed as they happen,
  outputs, termination protection, `--no-rollback` refused on a replacement,
  large templates placed in the asset bucket and deployed by URL, and a
  scripted fake of CloudFormation that runs the whole state machine in tests.
- **Assets.** A directory of files hashed into an identity (relative paths,
  modes, content hashes; nothing time- or machine-derived), zipped
  deterministically at deploy, uploaded to
  `ruby-cdk-assets-<account>-<region>` with the bucket's expected owner
  named on every call. The bootstrap stack with its pre-flight, and
  `ruby-cdk bootstrap`.
- **Security rules.** `rake nag`: seventeen rules over a template as a plain
  Hash (open security groups, wildcard principals, secrets in the
  environment, unencrypted storage, retired runtimes), suppressions from
  resource metadata or `.ruby-cdk/nag.yml`, measured against cfn-nag's own
  fixture templates.
- **The test kit.** `RubyCdk::Test`, the equivalent of the CDK's assertions:
  the ten matchers, `Capture`, and `Template` with its queries, so
  infrastructure tests read like CDK tests.
- **Curated constructs.** `S3::Bucket`, `IAM::Role`, `Lambda::Function`,
  `DynamoDB::Table`, `SQS::Queue`, `SNS::Topic`, `Logs::LogGroup`, with the
  Grant shape and `PolicyStatement`: the CDK's action sets, granted to
  identities only, with an app example that deploys for real.
- **The diff.** `ruby-cdk diff`: the deployed template against the synthesized
  one, normalized copies compared deep-equal, replacements priced from the
  vendored model, replacement propagated through `Ref`/`Fn::` references, and
  a security view that walks every policy-document property in every
  resource. It writes nothing to the account.
- **The command line.** `synth`, `ls`, `deploy`, `destroy`, `validate`,
  `bootstrap`, `version` — with the CDK's stack-selection rules, approval
  questions that refuse when no terminal can answer, an exit code per
  failure class, `--json`, `--help` on every command, and an examples
  directory (`hello`, `lambda`, `app`).
- **CI.** Every gate check as its own parallel job; determinism (every
  example, cross-seed); the parity scoreboard against 1,551 cases of the
  CDK's own tests (445 ported, all passing, the rest listed with their
  reason); a deploy-and-destroy run against the AWS Emulator in a container;
  weekly refreshes of the CDK corpus and the AWS schema sources, opening
  pull requests when they move.

### Changed

- The logical-ID rules of the CDK applied where the developer meets them:
  letters and digits, refused where an element is declared. A description
  over 512 characters and a cycle between stacks are refused the same way.

## [0.0.1] - 2026-11-23

### Added

- Gem skeleton and a CLI with `ruby-cdk version`.
- Rakefile gates: tests that run with no AWS credential reachable, a coverage
  floor, style, types, and a purity check that fails on Node usage or on a
  subprocess call in the shipped code.
- A CI workflow that runs every check as its own parallel job, plus a clean
  install in an image with no build tools.

[Unreleased]: https://github.com/a-safe-digital/ruby-cdk/compare/v0.4.0...main
[0.4.0]: https://github.com/a-safe-digital/ruby-cdk/releases/tag/v0.4.0
[0.3.0]: https://github.com/a-safe-digital/ruby-cdk/releases/tag/v0.3.0
[0.2.0]: https://github.com/a-safe-digital/ruby-cdk/releases/tag/v0.2.0
[0.1.0]: https://github.com/a-safe-digital/ruby-cdk/releases/tag/v0.1.0
[0.0.1]: https://github.com/a-safe-digital/ruby-cdk/releases/tag/v0.0.1
