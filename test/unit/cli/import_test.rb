# frozen_string_literal: true

require "test_helper"
require "support/cli_helpers"

# `import`, in process: the command line over the engine, with the engine's
# own fakes behind the command line's client factory. The CDK's own scenarios
# are ported in test/cdk/cli/import_test.rb; these hold the command's own
# decisions: the mapping and the file of it, the messages, the stack
# selection, the --json record, and the exit codes of section 14. The
# interactive questions need a terminal to answer them, which an in-process
# run has none of; the questions themselves are held where the CDK's are
# ported, against the fake output, and here the flag form carries them.
class CliImportTest < CliHelpers::TestCase
  D = RubyCdk::Deploy

  APP = <<~RUBY
    require "ruby-cdk"
    RubyCdk::App.new do |app|
      RubyCdk::Stack.new(app, "import-me") { resource("MyQueue", "AWS::SQS::Queue") }
    end
  RUBY
  TWO_STACKS = <<~RUBY
    require "ruby-cdk"
    RubyCdk::App.new do |app|
      RubyCdk::Stack.new(app, "first") { resource("Queue", "AWS::SQS::Queue") }
      RubyCdk::Stack.new(app, "second") { resource("Table", "AWS::DynamoDB::Table") }
    end
  RUBY
  MAPPING = '{"MyQueue":{"QueueName":"TheQueueName"}}'
  FORMAT_VERSION = { "AWSTemplateFormatVersion" => "2010-09-09" }.freeze
  DEPLOYED = JSON.generate(FORMAT_VERSION.merge({ "Resources" => {} }))

  def given_deployed(aws, template = DEPLOYED)
    aws.cfn.stack("import-me", status: "UPDATE_COMPLETE", template: template)
  end

  def imported(aws, *words)
    cli("import", "import-me", *words, *unattended, aws:)
  end

  # --- the mapping and its file

  def test_the_mapping_flag_imports_what_it_names
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    assert_equal 0, imported(aws, "--resource-mapping-inline", MAPPING).code
    created = aws.cfn.calls_to(:create_change_set).first
    assert_equal [ D::ResourceToImport.new(logical_resource_id: "MyQueue", resource_type: "AWS::SQS::Queue",
      resource_identifier: { "QueueName" => "TheQueueName" }) ], created.kwargs[:resources_to_import]
  end

  def test_the_mapping_file_is_read_and_the_json_of_it_is_checked
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)
    File.write(File.join(dir, "mapping.json"), MAPPING)

    assert_equal 0, imported(aws, "--resource-mapping", "mapping.json").code
    refute_empty aws.cfn.calls_to(:create_change_set)

    File.write(File.join(dir, "broken.json"), "{not json")
    broken = imported(aws, "--resource-mapping", "broken.json")
    assert_equal 1, broken.code
    assert_includes broken.err.string, "Could not parse resource mapping as JSON"
  end

  def test_a_mapping_file_that_is_not_there_is_a_usage_error
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = imported(aws, "--resource-mapping", "absent.json")

    assert_equal 1, result.code
    assert_includes result.err.string, "The resource mapping file could not be read"
    assert_empty aws.cfn.calls_to(:create_change_set)
  end

  def test_record_resource_mapping_writes_the_file_and_imports_nothing
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = imported(aws, "--resource-mapping-inline", MAPPING, "--record-resource-mapping", "mapping.json")

    assert_equal 0, result.code
    assert_equal({ "MyQueue" => { "QueueName" => "TheQueueName" } }, JSON.parse(File.read(File.join(dir, "mapping.json"))))
    assert_empty aws.cfn.calls_to(:create_change_set)
    assert_includes result.err.string, "mapping file written."
  end

  # --- the messages

  def test_no_new_resources_skips_the_import
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws, JSON.generate(FORMAT_VERSION.merge({
      "Resources" => { "MyQueue" => { "Type" => "AWS::SQS::Queue" } }
    })))

    result = imported(aws, "--resource-mapping-inline", MAPPING)

    assert_equal 0, result.code
    assert_includes result.err.string, "no new resources compared to the currently deployed stack, skipping import."
    assert_empty aws.cfn.calls_to(:create_change_set)
  end

  def test_nothing_selected_says_so
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = imported(aws, "--resource-mapping-inline", '{"Other":{"QueueName":"q"}}')

    assert_equal 0, result.code
    assert_includes result.err.string, "No resources selected for import."
    assert_includes result.err.string, "Unrecognized resource identifiers in mapping file: Other"
    assert_empty aws.cfn.calls_to(:create_change_set)
  end

  def test_a_mapping_that_names_a_resource_the_app_lost_is_skipped_not_imported
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = imported(aws, "--resource-mapping-inline", '{"Vanished":{"QueueName":"q"}}')

    assert_equal 0, result.code
    # The candidate the mapping does not name is announced as skipped, and
    # the mapping key that is no candidate is warned about.
    assert_includes result.err.string, "MyQueue: skipping"
    assert_includes result.err.string, "Unrecognized resource identifiers in mapping file: Vanished"
    assert_empty aws.cfn.calls_to(:create_change_set)
  end

  # --- the selection and the terminal

  def test_without_a_terminal_the_mapping_is_required
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = imported(aws)

    assert_equal 1, result.code
    assert_includes result.err.string, "--resource-mapping or --resource-mapping-inline is required when input is not a terminal"
    assert_empty aws.cfn.calls_to(:create_change_set)
  end

  def test_a_selection_of_two_stacks_is_ambiguous
    write_app(TWO_STACKS)
    aws = CliHelpers::FakeAws.new

    result = cli("import", "first", "second", "--resource-mapping-inline", "{}", *unattended, aws:)

    assert_equal 1, result.code
    assert_includes result.err.string, "Stack selection is ambiguous, please choose a specific stack for import [first, second]"
    assert_empty aws.cfn.calls_to(:create_change_set)
  end

  # --- the flags

  def test_the_change_set_name_and_no_execute_reach_the_change_set
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = imported(aws, "--resource-mapping-inline", MAPPING, "--change-set-name", "mine", "--no-execute")

    assert_equal 0, result.code
    assert_equal "mine", aws.cfn.calls_to(:create_change_set).first.args[1]
    assert_empty aws.cfn.calls_to(:execute_change_set)
    assert_equal 1, aws.cfn.change_sets.length
  end

  def test_a_rejected_change_set_is_exit_3
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)
    aws.cfn.on(:create_change_set, RubyCdk::ChangeSetRejected.new("ValidationError: the queue is not importable"))

    result = imported(aws, "--resource-mapping-inline", MAPPING)

    assert_equal 3, result.code
    assert_includes result.err.string, "the queue is not importable"
  end

  # --- --json

  def test_the_json_record_carries_the_import_changes
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = cli("import", "import-me", "--resource-mapping-inline", MAPPING, "--json", *unattended, aws:)

    assert_equal 0, result.code
    record = result.records.first
    assert_equal "import-me", record["name"]
    assert_equal "deployed", record["outcome"]
    assert_equal 0, record["exit_code"]
    assert_equal "Import", record["changes"].first["action"]
    assert_equal "MyQueue", record["changes"].first["logical_id"]
    assert_equal({}, record["outputs"])
  end

  # --- the questions, through the output port

  def test_the_questions_are_answered_through_the_output_port
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    out = D::Fakes::Output.new(requests: [ "TheQueueName" ])
    selected, = RubyCdk::Cli::Import.from_questions(
      ImportSessionStub.new(io: StringIO.new, output: out), aws.cfn, "{}", [ "MyQueue" ],
      { "MyQueue" => { "Type" => "AWS::SQS::Queue" } }, D::DeployOptions.new(yes: false, account: CliHelpers::ACCOUNT)
    )

    assert_equal [ { logical_resource_id: "MyQueue", resource_identifier: { "QueueName" => "TheQueueName" } } ], selected
    assert_equal [ "MyQueue (AWS::SQS::Queue): enter QueueName" ], out.typed_questions
  end

  def test_a_non_object_json_mapping_is_a_usage_error
    write_app(APP)
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)

    result = imported(aws, "--resource-mapping-inline", "[1, 2]")

    assert_equal 1, result.code
    assert_includes result.err.string, "Could not parse resource mapping as JSON"
    assert_empty aws.cfn.calls_to(:create_change_set)
  end

  def test_interactive_import_collects_identifiers_and_skips_unsupported_types
    write_app(<<~RUBY)
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "import-me", env: RubyCdk::Env.new(account: "#{CliHelpers::ACCOUNT}", region: "#{CliHelpers::REGION}")) do
          resource("MyQueue", "AWS::SQS::Queue")
          resource("Handle", "AWS::CloudFormation::WaitConditionHandle")
        end
      end
    RUBY
    aws = CliHelpers::FakeAws.new
    given_deployed(aws)
    out = CliHelpers::Terminal.new
    err = StringIO.new
    stdin = CliHelpers::Terminal.new("TheQueueName\ny\n")
    io = RubyCdk::Cli::Io.new(out:, err:, stdin:)

    code = Dir.chdir(dir) { RubyCdk::CLI.run([ "import", "import-me" ], io:, aws:) }

    assert_equal 0, code
    assert_includes err.string, "Handle: unsupported resource type AWS::CloudFormation::WaitConditionHandle, skipping import."
    assert_includes err.string, "Some resources were skipped."
    created = aws.cfn.calls_to(:create_change_set).first
    assert_equal [ "MyQueue" ], created.kwargs[:resources_to_import].map(&:logical_resource_id)
  end

  def test_import_with_pending_updates_runs_follow_up_deploy_when_confirmed
    write_app(<<~RUBY)
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "import-me", env: RubyCdk::Env.new(account: "#{CliHelpers::ACCOUNT}", region: "#{CliHelpers::REGION}")) do
          resource("MyQueue", "AWS::SQS::Queue")
        end
      end
    RUBY
    aws = CliHelpers::FakeAws.new
    given_deployed(aws, JSON.generate(FORMAT_VERSION.merge({
      "Resources" => { "OldQueue" => { "Type" => "AWS::SQS::Queue" } }
    })))
    out = CliHelpers::Terminal.new
    err = StringIO.new
    stdin = CliHelpers::Terminal.new("y\ny\ny\ny\n")
    io = RubyCdk::Cli::Io.new(out:, err:, stdin:)

    code = Dir.chdir(dir) do
      RubyCdk::CLI.run([ "import", "import-me", "--resource-mapping-inline", MAPPING ], io:, aws:)
    end

    assert_equal 0, code
    assert_includes err.string, "Import complete. The stack now matches your CDK app."
    assert_equal 2, aws.cfn.calls_to(:create_change_set).length
  end

  ImportSessionStub = Struct.new(:io, :output, keyword_init: true)
end
