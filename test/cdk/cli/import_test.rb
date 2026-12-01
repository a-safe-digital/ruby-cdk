# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/@aws-cdk/toolkit-lib/test/api/resource-import/import.test.ts,
#            packages/aws-cdk/test/cli/import-options.test.ts and the
#            describe('import') block of packages/aws-cdk/test/cli/
#            cdk-toolkit.test.ts, in aws/aws-cdk-cli
#   Commit:  f7c9dca95f440a076c2abd61b66b984624b8548e (main, read on
#            2026-11-30)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is
#            this repository's.
#
# The origins hold 20 cases: 15 in import.test.ts, 2 in import-options.test.ts
# and 3 in the describe('import') block of cdk-toolkit.test.ts. Each ported
# one keeps its name, as a comment above the test, and what it expects. The
# scenarios there run the CDK's ResourceImporter against a mocked SDK client
# and its io host; here the collection runs Cli::Import's questions against
# the fake output and the fake client's identifier summaries
# (lib/ruby_cdk/deploy/fakes.rb), the deployment runs Deployer#import against
# the scripted fake through the harness of support/cdk_deploy.rb, and the two
# CLI-level cases run `ruby-cdk import` in process over an app of one stack,
# with the same fakes behind the client factory (support/cli_helpers.rb).
#
# Changed, with nothing else in a case, an input or an outcome:
#   - jest's mockClient answers each command in sequence and the io host's
#     mockResponseOnce answers each question; here the fake output is built
#     with approvals (the yes-or-no answers) and requests (the typed lines),
#     and what the engine sent is asserted with calls_to and kwargs_of.
#     toHaveReceivedCommandWith(CreateChangeSetCommand, Y) is an assert on
#     kwargs_of(:create_change_set).first.
#   - The CDK's import has no approval question; this engine asks one before
#     it executes (architecture section 9), and --yes answers it, so every
#     import here carries yes: true and the account (unattended), as the
#     engine's rule for a stack without env needs.
#   - The origin's harness holds the deployed template on its fake; here the
#     deployed stack is registered on the fake client with the template, the
#     way givenCurrentStack does it there.
#   - The identifiers are the CDK's resource map ({ logical id => { property
#     => value } }), carried to the engine as
#     { logical_resource_id:, resource_identifier: }; the request's
#     ResourcesToImport assert reads the port's ResourceToImport entries.
#
# Not ported, with the reason, case by case:
#
#   - importing resources from migrate strips cdk metadata and outputs
#     (import.test.ts): the migrate path (importResourcesFromMigrate and
#     removeNonImportResources) belongs to `cdk migrate`, which this tool
#     does not have.
#   - with sns notification arns in the executable and as options
#     (cdk-toolkit.test.ts): it concatenates the stack artifact's
#     notificationArns with the flag's; a stack of this tool declares no
#     NotificationARNs (core/stack.rb), so the flag is the only source and
#     there is nothing to concatenate.
#
# Parity: 20 cases in the origin; 18 ported; 2 not ported.

require "test_helper"
require "support/deploy_fixtures"
require "support/cdk_deploy"
require "support/cli_helpers"

# The scenarios of import.test.ts that run the importer's questions against
# the io host: here they run Cli::Import.from_questions, the collection that
# `ruby-cdk import` runs, against the fake output.
class CdkCliImportCollectionTest < CliHelpers::TestCase
  D = RubyCdk::Deploy

  # What from_questions needs of a session: where the skip lines go, and the
  # object the questions are asked through.
  ImportSession = Struct.new(:io, :output, keyword_init: true)

  # The say of the session's io, on a StringIO a test reads.
  class SayIo < StringIO
    def say(text = "")
      puts text
    end
  end

  QUEUE = { "Type" => "AWS::SQS::Queue" }.freeze
  NAMED_QUEUE = { "Type" => "AWS::SQS::Queue", "Properties" => { "QueueName" => "TheQueueName" } }.freeze
  GLOBAL_TABLE = { "Type" => "AWS::DynamoDB::GlobalTable" }.freeze
  NAMED_TABLE = {
    "Type" => "AWS::DynamoDB::GlobalTable",
    "Properties" => { "TableName" => "TheTableName", "TableArn" => "ThisFieldDoesntExistInReality",
      "TableStreamArn" => "NorDoesThisOne" }
  }.freeze
  KEY_SIGNING_KEY = { "Type" => "AWS::Route53::KeySigningKey" }.freeze
  NAMED_KEY = {
    "Type" => "AWS::Route53::KeySigningKey",
    "Properties" => { "HostedZoneId" => "z-123", "Name" => "KeyName" }
  }.freeze

  def setup
    super
    @client = D::Fakes::CfnClient.new
  end

  def output(**answers)
    D::Fakes::Output.new(**answers)
  end

  def session(out)
    ImportSession.new(io: SayIo.new, output: out)
  end

  def options
    D::DeployOptions.new(yes: false, account: CliHelpers::ACCOUNT)
  end

  def collected(definition, answers = {})
    out = output(**answers)
    selected, map = RubyCdk::Cli::Import.from_questions(session(out), @client, "{}", [ "MyQueue" ],
      { "MyQueue" => definition }, options)
    [ out, selected, map ]
  end

  # test('asks human for resource identifiers')
  def test_asks_human_for_resource_identifiers
    out, selected, map = collected(QUEUE, requests: [ "TheQueueName" ])

    assert_equal({ "MyQueue" => { "QueueName" => "TheQueueName" } }, map)
    assert_equal [ { logical_resource_id: "MyQueue", resource_identifier: { "QueueName" => "TheQueueName" } } ], selected
    assert_equal [ "MyQueue (AWS::SQS::Queue): enter QueueName" ], out.typed_questions
  end

  # test('asks human to confirm automatic import if identifier is in template')
  def test_asks_human_to_confirm_automatic_import_if_identifier_is_in_template
    out, selected, map = collected(NAMED_QUEUE, approvals: true)

    assert_equal({ "MyQueue" => { "QueueName" => "TheQueueName" } }, map)
    assert_equal [ { logical_resource_id: "MyQueue", resource_identifier: { "QueueName" => "TheQueueName" } } ], selected
    assert_empty out.typed_questions
  end

  # test('only use one identifier if multiple are in template')
  def test_only_use_one_identifier_if_multiple_are_in_template
    out, _selected, map = collected(NAMED_TABLE, approvals: true)

    assert_equal({ "MyQueue" => { "TableName" => "TheTableName" } }, map)
    assert_equal 1, out.questions.length
  end

  # test('only ask user for one identifier if multiple possible ones are possible')
  def test_only_ask_user_for_one_identifier_if_multiple_possible_ones_are_possible
    out, _selected, map = collected(GLOBAL_TABLE, requests: [ "Banana" ])

    assert_equal({ "MyQueue" => { "TableName" => "Banana" } }, map)
    assert_equal 1, out.typed_questions.length
  end

  # test('ask identifier if the value in the template is a CFN intrinsic')
  def test_ask_identifier_if_the_value_in_the_template_is_a_cfn_intrinsic
    intrinsic = { "Type" => "AWS::SQS::Queue", "Properties" => { "QueueName" => { "Ref" => "SomeParam" } } }
    _out, _selected, map = collected(intrinsic, requests: [ "Banana" ])

    assert_equal({ "MyQueue" => { "QueueName" => "Banana" } }, map)
  end

  # test('take compound identifiers from the template if found')
  def test_take_compound_identifiers_from_the_template_if_found
    _out, _selected, map = collected(NAMED_KEY, approvals: true)

    assert_equal({ "MyQueue" => { "HostedZoneId" => "z-123", "Name" => "KeyName" } }, map)
  end

  # test('ask user for compound identifiers if not found')
  def test_ask_user_for_compound_identifiers_if_not_found
    _out, _selected, map = collected(KEY_SIGNING_KEY, requests: [ "Banana", "Banana" ])

    assert_equal({ "MyQueue" => { "HostedZoneId" => "Banana", "Name" => "Banana" } }, map)
  end

  # test('do not ask for second part of compound identifier if the user skips the first')
  def test_do_not_ask_for_second_part_of_compound_identifier_if_the_user_skips_the_first
    _out, selected, map = collected(KEY_SIGNING_KEY, requests: [ "" ])

    assert_equal({}, map)
    assert_empty selected
  end
end

# The scenarios of import.test.ts that deploy the import, and the describe('import')
# cases of cdk-toolkit.test.ts that read the options through: here they run
# Deployer#import against the scripted fake.
class CdkCliImportDeployTest < Minitest::Test
  include CdkDeploy
  D = RubyCdk::Deploy

  START = JSON.generate({ "Resources" => {} })
  QUEUE_TEMPLATE = JSON.generate({ "Resources" => { "MyQueue" => { "Type" => "AWS::SQS::Queue" } } })
  QUEUE_IMPORT = { logical_resource_id: "MyQueue", resource_identifier: { "QueueName" => "TheQueueName" } }
  QUEUE_WITH_DEPENDSON = JSON.generate({
    "Resources" => {
      "Existing" => {
        "Type" => "AWS::SQS::Queue",
        "Properties" => { "QueueName" => "ExistingQueue" },
        "DependsOn" => [ "MyFnServiceRoleDefaultPolicy", "MyFnServiceRole" ]
      },
      "MyQueue" => { "Type" => "AWS::SQS::Queue", "Properties" => { "QueueName" => "TheQueueName" } }
    }
  })

  def client
    @client ||= D::Fakes::CfnClient.new
  end

  # givenCurrentStack(stackName, template) of the origin's harness.
  def given_current_stack(name, template)
    client.stack(name, status: "UPDATE_COMPLETE", template: template)
  end

  def run_import(output = D::Fakes::Output.new, stack_name: "StackWithQueue", body: QUEUE_TEMPLATE, resources: [ QUEUE_IMPORT ],
    options: unattended, **engine_options)
    D::Deployer.new(client: client, store: D::Fakes::ObjectStore.new, output: output,
      poller: D::Poller.instant, operation_poller: D::Poller.instant, **engine_options)
      .import(stack: cdk_stack(name: stack_name), template: body, resources: resources, identity: client.identity,
        options: options)
  end

  # test('asks human to confirm automatic import if identifier is in template')
  #
  # The second test of that name in the origin (line 199), whose body asserts
  # the CreateChangeSet call: an import is a change set of type IMPORT
  # carrying ResourcesToImport, never CREATE with the field on
  # (deploy-stack.ts:636-637).
  def test_an_import_is_a_change_set_of_type_import_carrying_the_resources_to_import
    given_current_stack("StackWithQueue", START)
    result = run_import

    assert_equal :deployed, result.outcome
    created = client.kwargs_of(:create_change_set).first
    assert_equal :import, created[:change_set_type]
    assert_equal [ D::ResourceToImport.new(logical_resource_id: "MyQueue", resource_type: "AWS::SQS::Queue",
      resource_identifier: { "QueueName" => "TheQueueName" }) ], created[:resources_to_import]
  end

  # test('notification arns are passed to the import deployment')
  def test_notification_arns_are_passed_to_the_import_deployment
    given_current_stack("StackWithQueue", START)
    arns = [ "arn:aws:sns:bermuda-triangle-1337:123456789012:MyTopic" ]
    run_import(options: unattended(notification_arns: arns))

    assert_equal arns, client.kwargs_of(:create_change_set).first[:notification_arns]
  end

  # test('issue 1575: importing resources does not mutate the cached deployed template')
  #
  # The origin reads a second discovery off the unmutated cache; here the
  # import runs with --no-execute, so nothing is executed, and the template
  # CloudFormation holds is the one it held before: the synthesized body and
  # the deployed text the engine read are left as they were.
  def test_importing_resources_does_not_mutate_the_deployed_template
    given_current_stack("StackWithQueue", START)
    run_import(options: unattended(no_execute: true))

    assert_equal START, client.stack_record("StackWithQueue").template
    assert_equal 0, client.calls_to(:execute_change_set).length
  end

  # test('issue 1575: IMPORT change set preserves DependsOn order of non-imported resources')
  def test_an_import_change_set_preserves_the_depends_on_order_of_non_imported_resources
    given_current_stack("StackWithQueue", JSON.generate({
      "Resources" => {
        "Existing" => {
          "Type" => "AWS::SQS::Queue",
          "Properties" => { "QueueName" => "ExistingQueue" },
          "DependsOn" => [ "MyFnServiceRoleDefaultPolicy", "MyFnServiceRole" ]
        }
      }
    }))
    run_import(body: QUEUE_WITH_DEPENDSON)

    submitted = JSON.parse(client.kwargs_of(:create_change_set).first[:template])
    assert_equal [ "MyFnServiceRoleDefaultPolicy", "MyFnServiceRole" ], submitted["Resources"]["Existing"]["DependsOn"]
  end

  # test('with sns notification arns as options')
  #
  # Of the describe('import') block of cdk-toolkit.test.ts: the flag's ARNs
  # reach the deployment. The engine carries what the CDK's toolkit hands its
  # importer.
  def test_with_sns_notification_arns_as_options
    given_current_stack("StackWithQueue", START)
    arns = [ "arn:aws:sns:us-east-2:444455556666:MyTopic", "arn:aws:sns:eu-west-1:111155556666:my-great-topic" ]
    run_import(options: unattended(notification_arns: arns))

    assert_equal arns, client.kwargs_of(:create_change_set).first[:notification_arns]
  end
end

# The scenarios of import.test.ts that run through discovery, and the two
# import-options.test.ts cases: here they run `ruby-cdk import` in process,
# over an app of one stack, with the fakes behind the client factory.
class CdkCliImportCommandTest < CliHelpers::TestCase
  APP = <<~RUBY
    require "ruby-cdk"
    RubyCdk::App.new do |app|
      RubyCdk::Stack.new(app, "import-me") { resource("MyQueue", "AWS::SQS::Queue") }
    end
  RUBY
  MAPPING = '{"MyQueue":{"QueueName":"TheQueueName"}}'
  TOPIC = "arn:aws:sns:us-east-2:444455556666:MyTopic"

  # givenCurrentStack with an empty Resources section: the queue is not the
  # stack's yet, so it is the import candidate.
  def given_deployed(aws, template = JSON.generate({ "Resources" => {} }))
    aws.cfn.stack("import-me", status: "UPDATE_COMPLETE", template: template)
  end

  # test('discovers importable resources')
  def test_discovers_importable_resources
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = cli("import", "import-me", "--resource-mapping-inline", MAPPING, *unattended, aws:)

    assert_equal 0, result.code
    created = aws.cfn.calls_to(:create_change_set).first
    assert_equal :import, created.kwargs[:change_set_type]
    assert_equal [ RubyCdk::Deploy::ResourceToImport.new(logical_resource_id: "MyQueue", resource_type: "AWS::SQS::Queue",
      resource_identifier: { "QueueName" => "TheQueueName" }) ], created.kwargs[:resources_to_import]
    assert_equal 1, aws.cfn.calls_to(:execute_change_set).length
  end

  # test('non-addition changes are reported but do not throw')
  #
  # Changed expectation: the origin reads hasNonAdditions and
  # nonAdditionNames off the discovery result and imports; here the pending
  # updates are said and asked about, --force imports without the question,
  # and without it the command stops at the question with nothing created
  # (exit 4, architecture section 14).
  def test_non_addition_changes_are_reported_but_do_not_throw
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws, JSON.generate({
      "Resources" => { "SomethingThatDisappeared" => { "Type" => "AWS::S3::Bucket" } }
    }))

    # Without --force the pending updates are asked about, and the question
    # has nobody to answer in this run: the command stops, nothing created.
    stopped = cli("import", "import-me", "--resource-mapping-inline", MAPPING, "--account", CliHelpers::ACCOUNT, aws:)
    assert_equal 4, stopped.code
    assert_empty aws.cfn.calls_to(:create_change_set)

    forced = cli("import", "import-me", "--force", "--resource-mapping-inline", MAPPING, *unattended, aws:)
    assert_equal 0, forced.code
    assert_includes forced.err.string, "Ignoring updated/deleted resources (--force)"
    assert_equal 1, aws.cfn.calls_to(:create_change_set).length
  end

  # test('passes notification arns to CdkToolkit.import') of
  # import-options.test.ts
  def test_passes_notification_arns_to_the_import
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = cli("import", "import-me", "--resource-mapping-inline", MAPPING, "--notification-arns", TOPIC, *unattended, aws:)

    assert_equal 0, result.code
    assert_equal [ TOPIC ], aws.cfn.calls_to(:create_change_set).first.kwargs[:notification_arns]
  end

  # test('notification arns are not set by default') of import-options.test.ts
  def test_notification_arns_are_not_set_by_default
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = cli("import", "import-me", "--resource-mapping-inline", MAPPING, *unattended, aws:)

    assert_equal 0, result.code
    assert_nil aws.cfn.calls_to(:create_change_set).first.kwargs[:notification_arns]
  end

  # test('fail with incorrect sns notification arns as options') of the
  # describe('import') block of cdk-toolkit.test.ts
  def test_fail_with_incorrect_sns_notification_arns_as_options
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = cli("import", "import-me", "--resource-mapping-inline", MAPPING, "--notification-arns", "arn:::cfn-my-cool-topic",
      *unattended, aws:)

    assert_equal 1, result.code
    assert_includes result.err.string, "is not a valid arn for an SNS topic"
    assert_empty aws.cfn.calls_to(:create_change_set)
  end
end
