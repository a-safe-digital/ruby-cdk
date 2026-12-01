# frozen_string_literal: true

require "test_helper"
require "support/deploy_fixtures"

# The engine's import: Deployer#import against the scripted fake (architecture
# section 9; the CDK's flow is api/resource-import/importer.ts and
# deploy-stack.ts:633-645 at f7c9dca95f440a076c2abd61b66b984624b8548e). The
# CDK's own scenarios are ported in test/cdk/cli/import_test.rb; these hold
# what the engine does around them: what the change set carries, what an
# execution leaves on the fake stack, the refusals, and the exit codes of
# section 14.
class DeployImportTest < Minitest::Test
  include DeployFixtures
  D = RubyCdk::Deploy

  START = JSON.generate({ "Description" => "deployed", "Resources" => {} })
  QUEUE = { "Type" => "AWS::SQS::Queue" }.freeze
  SYNTHESIZED = JSON.generate({ "Description" => "synthesized", "Resources" => { "MyQueue" => QUEUE } })
  IMPORT = { logical_resource_id: "MyQueue", resource_identifier: { "QueueName" => "TheQueueName" } }

  def client
    @client ||= D::Fakes::CfnClient.new
  end

  def run_import(output = D::Fakes::Output.new, body: SYNTHESIZED, resources: [ IMPORT ], options: unattended,
    change_set_name: D::Deployer::IMPORT_CHANGE_SET_NAME, **engine_options)
    D::Deployer.new(client: client, store: D::Fakes::ObjectStore.new, output: output,
      poller: D::Poller.instant, operation_poller: D::Poller.instant, **engine_options)
      .import(stack: Stack.new(stack_name: "import-me"), template: body, resources: resources,
        identity: client.identity, options: options, change_set_name: change_set_name)
  end

  # --- what the change set carries

  # The CLI passes its --change-set-name through nil when the flag is not
  # given; the import holds its own default then, instead of sending the nil
  # to CloudFormation (2026-12-01: the nil reached create_change_set's
  # params and the real stack refused the request for the missing name).
  def test_a_nil_change_set_name_takes_the_import_default
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    result = run_import(change_set_name: nil)

    assert_equal :deployed, result.outcome
    assert_equal D::Deployer::IMPORT_CHANGE_SET_NAME, client.calls_to(:create_change_set).first.args[1],
      "the default name reached the change set"
  end

  def test_the_change_set_is_an_import_carrying_the_resources
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    result = run_import

    assert_equal :deployed, result.outcome
    created = client.kwargs_of(:create_change_set).first
    assert_equal :import, created[:change_set_type]
    assert_equal [ D::ResourceToImport.new(logical_resource_id: "MyQueue", resource_type: "AWS::SQS::Queue",
      resource_identifier: { "QueueName" => "TheQueueName" }) ], created[:resources_to_import]
    # OnStackFailure is a creation's field; the CDK sends none on an import.
    assert_nil created[:on_stack_failure]
  end

  def test_the_change_set_template_is_the_deployed_one_with_the_additions_in_it
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    run_import

    submitted = JSON.parse(client.kwargs_of(:create_change_set).first[:template])
    assert_equal "deployed", submitted["Description"]
    assert_equal "Retain", submitted["Resources"]["MyQueue"]["DeletionPolicy"]
    # The synthesized body is not what an import sends: only the addition
    # from it is.
    assert_equal [ "MyQueue" ], submitted["Resources"].keys
  end

  def test_an_imported_definition_keeps_the_deletion_policy_it_has
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    kept = JSON.generate({ "Resources" => { "MyQueue" => { "Type" => "AWS::SQS::Queue", "DeletionPolicy" => "Snapshot" } } })
    run_import(body: kept)

    submitted = JSON.parse(client.kwargs_of(:create_change_set).first[:template])
    assert_equal "Snapshot", submitted["Resources"]["MyQueue"]["DeletionPolicy"]
  end

  def test_the_synthesized_body_is_left_as_it_was_given
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    run_import

    # The engine worked on its own parse of the body: the caller's body
    # carries no DeletionPolicy, the submitted template does.
    assert_nil JSON.parse(SYNTHESIZED)["Resources"]["MyQueue"]["DeletionPolicy"]
    assert_equal QUEUE, JSON.parse(SYNTHESIZED)["Resources"]["MyQueue"]
    assert_equal "Retain", JSON.parse(client.kwargs_of(:create_change_set).first[:template])["Resources"]["MyQueue"]["DeletionPolicy"]
  end

  def test_a_parameter_not_named_again_goes_back_as_use_previous_value
    deployed = JSON.generate({
      "Parameters" => { "Env" => { "Type" => "String", "Default" => "dev" }, "Name" => { "Type" => "String" } },
      "Resources" => {}
    })
    client.stack("import-me", status: "UPDATE_COMPLETE", template: deployed, parameters: { "Name" => "prod" })
    run_import

    assert_equal [ { parameter_key: "Name", use_previous_value: true } ],
      client.kwargs_of(:create_change_set).first[:parameters]
  end

  # --- what an execution leaves on the stack

  def test_the_imported_resource_belongs_to_the_stack_after_execution
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    run_import

    record = client.stack_record("import-me")
    assert_equal "IMPORT_COMPLETE", record.status
    assert_equal [ D::StackResource.new(logical_id: "MyQueue", status: "IMPORT_COMPLETE", physical_id: "TheQueueName") ],
      record.resources
    assert_equal "TheQueueName", client.list_resources("import-me").first.physical_id
  end

  def test_the_deployed_template_holds_the_import_after_execution
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    run_import

    assert_equal "MyQueue", JSON.parse(client.stack_record("import-me").template)["Resources"].keys.first
  end

  def test_an_import_into_an_absent_stack_creates_it
    result = run_import

    assert_equal :deployed, result.outcome
    created = client.kwargs_of(:create_change_set).first
    assert_equal :import, created[:change_set_type]
    assert_nil created[:on_stack_failure]
    # An absent stack has no change set of an earlier run to remove: the
    # import's change set is what brings it into existence.
    assert_empty client.calls_to(:delete_change_set)
    assert client.stack_record("import-me")
  end

  # --- the refusals, before any request

  def test_a_logical_id_not_in_the_template_is_refused
    error = assert_raises D::ImportableMissing do
      run_import(resources: [ { logical_resource_id: "Vanished", resource_identifier: { "QueueName" => "q" } } ])
    end

    assert_match(/has no resource "Vanished"/, error.message)
    assert_match(/Nothing was imported/, error.message)
    assert_empty client.calls
  end

  def test_an_import_of_a_stack_that_is_busy_is_refused
    client.stack("import-me", status: "UPDATE_IN_PROGRESS", template: START)
    error = assert_raises D::StackBusy do
      run_import
    end

    assert_match(/an operation is already running/, error.message)
    assert_empty client.calls_to(:create_change_set)
  end

  # --- the exits of section 14

  def test_no_execute_leaves_the_change_set_unexecuted
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    result = run_import(options: unattended(no_execute: true))

    assert_equal :not_executed, result.outcome
    assert_equal 0, result.exit_code
    assert_equal 1, client.change_sets.length
    assert_empty client.calls_to(:execute_change_set)
  end

  def test_a_refused_approval_deletes_the_change_set_and_executes_nothing
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    error = assert_raises D::ApprovalRequired do
      run_import(D::Fakes::Output.new(approvals: false), options: D::DeployOptions.new(yes: false, account: ACCOUNT))
    end

    assert_match(/Approval for the import into stack import-me was not given/, error.message)
    assert_empty client.change_sets
    assert_empty client.calls_to(:execute_change_set)
  end

  def test_an_operation_that_rolled_back_is_a_result_with_exit_code_5
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    client.execute_result("IMPORT_ROLLBACK_FAILED")
    client.emit("import-me", "IMPORT_ROLLBACK_FAILED", logical_id: "MyQueue", resource_type: "AWS::SQS::Queue",
      status_reason: "the queue is gone")
    out = D::Fakes::Output.new

    result = run_import(out)

    assert_equal :failed, result.outcome
    assert_equal 5, result.exit_code
    assert_match(/MyQueue \(AWS::SQS::Queue\) IMPORT_ROLLBACK_FAILED: the queue is gone/, out.failures.first)
  end

  def test_the_changes_of_an_import_are_shown_as_import_actions
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    out = D::Fakes::Output.new
    run_import(out)

    changes = out.shown_changes.flatten
    assert_equal "Import", changes.first.action
    assert_equal "MyQueue", changes.first.logical_id
    assert_equal "AWS::SQS::Queue", changes.first.resource_type
  end

  def test_the_change_set_name_is_the_import_one_by_default_and_taken_when_given
    client.stack("import-me", status: "UPDATE_COMPLETE", template: START)
    run_import
    assert_equal D::Deployer::IMPORT_CHANGE_SET_NAME, client.calls_to(:create_change_set).first.args[1]

    run_import(change_set_name: "mine")
    assert_equal "mine", client.calls_to(:create_change_set).last.args[1]
  end

  def test_import_rejects_deployed_templates_that_are_not_json_objects
    client.stack("import-me", status: "UPDATE_COMPLETE", template: "[1, 2]")
    non_object = assert_raises(D::InvalidTemplate) { run_import }
    assert_includes non_object.message, "is not a JSON object"

    client.stack("import-me", status: "UPDATE_COMPLETE", template: "{ broken")
    bad_json = assert_raises(D::InvalidTemplate) { run_import }
    assert_includes bad_json.message, "is not valid JSON"
  end
end
