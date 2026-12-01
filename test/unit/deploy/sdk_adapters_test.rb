# frozen_string_literal: true

require "test_helper"
require "tempfile"
require "ruby_cdk/deploy/sdk_adapters"

# The AWS SDK behind the two ports, on stub_responses, with stub credentials and
# an explicit region (D-024). Nothing here reaches AWS: test_helper has already
# pointed the shared config and credentials files at /dev/null and switched the
# metadata endpoint off, and every request is answered by a stub.
class SdkAdaptersTest < Minitest::Test
  S = RubyCdk::Deploy::Sdk
  D = RubyCdk::Deploy
  ACCOUNT = "111122223333"
  STUB = Aws::Credentials.new("stub", "stub")
  STACK_ID = "arn:aws:cloudformation:eu-west-1:#{ACCOUNT}:stack/blog/id-1"
  CHANGE_SET_ID = "arn:aws:cloudformation:eu-west-1:#{ACCOUNT}:changeSet/ruby-cdk-deploy-change-set/1"
  ValidationError = Aws::CloudFormation::Errors::ValidationError

  # A shared config file for the region tests: the default profile and a named
  # one, in different regions, so that mixing them up shows.
  CONFIG = <<~INI
    [default]
    region = eu-west-1

    [monitoring]
    region = eu-central-1

    [no-region]
    output = json
  INI

  # --- the helpers

  def cfn
    @cfn ||= S.cfn_client(region: "eu-west-1", credentials: STUB, stub_responses: true)
  end

  def store
    @store ||= S.object_store(region: "eu-west-1", credentials: STUB, stub_responses: true)
  end

  def stub_stack(status: "CREATE_COMPLETE", **fields)
    cfn.raw.stub_responses(:describe_stacks,
      { stacks: [ { stack_name: "blog", stack_id: STACK_ID, stack_status: status, creation_time: Time.utc(2026, 1, 1), **fields } ] })
  end

  # An error as AWS answers one: the class the SDK raises, with the message.
  def answered(klass, message)
    klass.new(nil, message)
  end

  def sent(client, operation)
    client.raw.api_requests.reverse.find { |request| request[:operation_name] == operation }[:params]
  end

  # Sets and removes environment variables for the block, and puts them back.
  def with_env(changes)
    before = changes.keys.to_h { |name| [ name, ENV[name] ] }
    changes.each { |name, value| value ? ENV[name] = value : ENV.delete(name) }
    yield
  ensure
    before.each { |name, value| value ? ENV[name] = value : ENV.delete(name) }
  end

  # No region from anywhere unless the block says so.
  def with_no_region_named
    with_env("AWS_REGION" => nil, "AMAZON_REGION" => nil, "AWS_DEFAULT_REGION" => nil, "AWS_PROFILE" => nil,
      "AWS_CONFIG_FILE" => "/dev/null", "AWS_SHARED_CREDENTIALS_FILE" => "/dev/null", "AWS_SDK_CONFIG_OPT_OUT" => "1") { yield }
  end

  # The config file above, as AWS_CONFIG_FILE, for a block. The credentials file stays at /dev/null.
  def with_config(file_name: "ruby-cdk-config")
    file = Tempfile.new(file_name)
    file.write(CONFIG)
    file.close
    with_env("AWS_CONFIG_FILE" => file.path, "AWS_SHARED_CREDENTIALS_FILE" => "/dev/null", "AWS_SDK_CONFIG_OPT_OUT" => nil,
      "AWS_REGION" => nil, "AMAZON_REGION" => nil, "AWS_DEFAULT_REGION" => nil) { yield file.path }
  ensure
    file&.unlink
  end

  # --- the clients

  def test_the_client_is_the_port_built_with_the_region_given_and_the_credentials_given
    assert_kind_of RubyCdk::Deploy::CfnClient, cfn
    assert_kind_of RubyCdk::Deploy::ObjectStore, store
    assert_equal "eu-west-1", cfn.raw.config.region
    assert_equal "eu-west-1", store.raw.config.region
    assert_equal "stub", cfn.raw.config.credentials.access_key_id, "the stub credentials, not the chain"
    assert_equal "stub", store.raw.config.credentials.access_key_id
  end

  def test_a_profile_narrows_the_client_to_it_and_nothing_else
    with_no_region_named do
      with_work = S.cfn_client(region: "eu-west-1", profile: "work", credentials: STUB, stub_responses: true)

      assert_equal "work", with_work.raw.config.profile
      refute_equal "work", cfn.raw.config.profile, "without one the chain is the SDK's own"
    end
  end

  def test_clients_are_the_two_ports_on_one_region
    pair = S.clients(profile: nil, region: "us-east-1", credentials: STUB, stub_responses: true)

    assert_equal %i[cfn store], S::Clients.members
    assert_kind_of RubyCdk::Deploy::CfnClient, pair.cfn
    assert_kind_of RubyCdk::Deploy::ObjectStore, pair.store
    assert_equal "us-east-1", pair.cfn.raw.config.region
    assert_equal "us-east-1", pair.store.raw.config.region
    assert pair.cfn.raw.config.stub_responses
    assert pair.store.raw.config.stub_responses
  end

  def test_clients_never_builds_a_client_without_a_region
    with_no_region_named do
      assert_raises(RubyCdk::PreconditionError) { S.clients(profile: nil, region: nil, credentials: STUB, stub_responses: true) }
      assert_raises(RubyCdk::PreconditionError) { S.clients(profile: "no-region", region: "", credentials: STUB, stub_responses: true) }
    end
  end

  def test_a_region_the_sdk_does_not_know_is_refused_before_a_client_is_built
    with_no_region_named do
      error = assert_raises(RubyCdk::PreconditionError) { S.clients(profile: nil, region: "mars-west-1", credentials: STUB) }

      assert_match(/"mars-west-1" is not a region the AWS SDK knows/, error.message)
      assert_match(/--region NAME/, error.message)
    end
  end

  # --- the region

  def test_the_region_given_is_the_one_used_whatever_the_profile_says
    with_config do
      assert_equal "us-east-1", S.resolve_region(profile: "monitoring", region: "us-east-1")
      assert_equal "us-east-1", S.resolve_region(profile: nil, region: "us-east-1")
    end
  end

  def test_a_region_given_as_blank_counts_as_none
    with_env("AWS_REGION" => "sa-east-1") do
      assert_equal "sa-east-1", S.resolve_region(profile: nil, region: "  ")
      assert_equal "sa-east-1", S.resolve_region(profile: "monitoring", region: "")
    end
  end

  def test_the_environment_comes_next_in_the_sdk_s_own_order
    with_config do
      with_env("AWS_REGION" => "us-east-1", "AMAZON_REGION" => "us-west-1", "AWS_DEFAULT_REGION" => "us-west-2") do
        assert_equal "us-east-1", S.resolve_region(profile: "monitoring", region: nil), "and before the profile's"
      end
      with_env("AMAZON_REGION" => "us-west-1", "AWS_DEFAULT_REGION" => "us-west-2") do
        assert_equal "us-west-1", S.resolve_region(profile: nil, region: nil)
      end
      with_env("AWS_REGION" => "", "AWS_DEFAULT_REGION" => "us-west-2") do
        assert_equal "us-west-2", S.resolve_region(profile: nil, region: nil), "a blank one is not a region"
      end
    end
  end

  def test_a_region_from_the_environment_is_checked_too
    with_no_region_named do
      with_env("AWS_REGION" => "mars-west-1") do
        error = assert_raises(RubyCdk::PreconditionError) { S.resolve_region(profile: nil, region: nil) }

        assert_match(/not a region the AWS SDK knows/, error.message)
      end
    end
  end

  # The pin the lead asked for: a named profile is never answered with the
  # default profile's region, which is what the wrong SharedConfig call does.
  def test_the_profile_names_its_own_region_never_the_default_profile_s
    with_config do |path|
      refute_match(%r{/\.aws/}, path, "the default paths are never read")

      assert_equal "eu-central-1", S.resolve_region(profile: "monitoring", region: nil)
      assert_equal "eu-west-1", S.resolve_region(profile: nil, region: nil), "and the default profile is the default"
      assert_equal "eu-west-1", S.resolve_region(profile: "default", region: nil)
    end
  end

  def test_the_trap_in_shared_config_is_real_and_this_code_does_not_fall_in_it
    with_config do |path|
      # How the SDK behaves, pinned so that a change in it is noticed:
      without_config = Aws::SharedConfig.new(profile: "monitoring", config_path: path, credentials_path: "/dev/null").region
      the_right_call = Aws::SharedConfig.new(config_enabled: true, config_path: path, credentials_path: "/dev/null").region(profile: "monitoring")
      the_wrong_call = Aws::SharedConfig.new(profile: "monitoring", config_enabled: true, config_path: path, credentials_path: "/dev/null").region

      assert_nil without_config, "the config file is read only with config_enabled"
      assert_equal "eu-central-1", the_right_call, "the profile is an option of region"
      assert_equal "eu-west-1", the_wrong_call, "profile: is ignored by new, so this is the default profile, in silence"
    end
  end

  def test_a_profile_that_names_no_region_and_a_profile_that_does_not_exist_refuse
    with_config do
      with_env("AWS_SDK_CONFIG_OPT_OUT" => nil) do
        missing = assert_raises(RubyCdk::PreconditionError) { S.resolve_region(profile: "no-region", region: nil) }
        assert_match(/the profile no-region names none in the shared config file/, missing.message)
        assert_match(/--region NAME/, missing.message)

        unknown = assert_raises(RubyCdk::PreconditionError) { S.resolve_region(profile: "nobody", region: nil) }
        assert_match(/the profile nobody names none/, unknown.message)
      end
    end
  end

  def test_the_shared_config_is_not_read_when_the_user_told_the_sdk_to_ignore_it
    with_config do
      with_env("AWS_SDK_CONFIG_OPT_OUT" => "1") do
        error = assert_raises(RubyCdk::PreconditionError) { S.resolve_region(profile: "monitoring", region: nil) }

        assert_match(/the profile monitoring names none in the shared config file/, error.message)
      end
    end
  end

  def test_when_nothing_names_a_region_the_command_refuses_and_says_where_one_comes_from
    with_no_region_named do
      error = assert_raises(RubyCdk::PreconditionError) { S.resolve_region(profile: nil, region: nil) }

      assert_match(/No region to deploy to: none was given/, error.message)
      assert_match(/AWS_REGION, AMAZON_REGION, AWS_DEFAULT_REGION/, error.message)
      assert_match(/the default profile names none in the shared config file/, error.message)
      assert_match(/Nothing was changed/, error.message)
      assert_match(/--region NAME/, error.message)
    end
  end

  def test_the_other_partitions_are_regions_too
    with_no_region_named do
      assert_equal "cn-north-1", S.resolve_region(profile: nil, region: "cn-north-1")
      assert_equal "us-gov-west-1", S.resolve_region(profile: nil, region: "us-gov-west-1")
    end
  end

  # --- stacks

  def test_a_stack_is_described_as_the_port_promises
    stub_stack(
      outputs: [ { output_key: "Url", output_value: "https://example.invalid", export_name: "blog-Url" } ],
      enable_termination_protection: true,
      parameters: [ { parameter_key: "Env", parameter_value: "prod" } ],
      tags: [ { key: "Team", value: "a" } ]
    )

    assert_equal :stable, cfn.stack_state("blog")
    assert_equal RubyCdk::Deploy::StackInfo.new(name: "blog", id: STACK_ID, status: "CREATE_COMPLETE",
      outputs: { "Url" => "https://example.invalid" }, termination_protection: true, notification_arns: []), cfn.stack_info("blog")
    assert_equal({ "Env" => "prod" }, cfn.stack_parameters("blog"))
    assert_equal [ { key: "Team", value: "a" } ], cfn.stack_tags("blog")
  end

  def test_every_group_of_statuses_is_placed_as_the_table_says
    { "UPDATE_ROLLBACK_COMPLETE" => :stable, "ROLLBACK_COMPLETE" => :rollback_complete, "UPDATE_FAILED" => :rollback_failed,
      "UPDATE_IN_PROGRESS" => :busy, "REVIEW_IN_PROGRESS" => :review, "DELETE_COMPLETE" => :absent }.each do |status, state|
      stub_stack(status: status)

      assert_equal state, cfn.stack_state("blog"), status
    end
  end

  def test_a_stack_that_is_not_there_is_absent_in_every_way
    cfn.raw.stub_responses(:describe_stacks, answered(ValidationError, "Stack with id blog does not exist"))
    cfn.raw.stub_responses(:get_template, answered(ValidationError, "Template does not exist for stack blog"))

    assert_equal :absent, cfn.stack_state("blog")
    assert_nil cfn.stack_info("blog")
    assert_nil cfn.get_template("blog")
    assert_equal({}, cfn.stack_parameters("blog"))
    assert_equal [], cfn.stack_tags("blog")
    assert_equal [], cfn.events("blog", after: nil)
  end

  def test_no_stack_in_the_answer_is_a_stack_that_is_not_there
    cfn.raw.stub_responses(:describe_stacks, { stacks: [] })

    assert_equal :absent, cfn.stack_state("blog")
    assert_nil cfn.stack_info("blog")
  end

  def test_another_validation_error_is_a_failure_not_a_missing_stack
    cfn.raw.stub_responses(:describe_stacks, answered(ValidationError, "1 validation error detected: bad stack name"))

    error = assert_raises(RubyCdk::PreconditionError) { cfn.stack_state("blog") }

    assert_match(/ValidationError: 1 validation error detected/, error.message)
    assert_equal "ValidationError", error.code
  end

  def test_a_status_this_tool_does_not_know_is_refused_not_guessed
    stub_stack(status: "SOMETHING_NEW")

    error = assert_raises(RubyCdk::PreconditionError) { cfn.stack_state("blog") }

    assert_match(/"SOMETHING_NEW".*does not know how to place/, error.message)
    assert_match(/Nothing was changed/, error.message)
  end

  # --- change sets

  # --- the change set that is not there

  # AWS's answer for a change set that was never created and for one already
  # deleted, as read on a real stack on 2026-11-29: the error ChangeSetNotFound
  # with these words. What the SDK raises for it is the class
  # Aws::CloudFormation::Errors::ChangeSetNotFound with code "ChangeSetNotFound"
  # -- read the same day with this gem's own SDK against the real stack, which
  # is why the stub builds that class and not the modelled
  # ChangeSetNotFoundException, whose code would be its own name. The adapter
  # raises the typed error for it, so the engine rescues a class and never the
  # wording -- the wording is what broke every update through a change set on a
  # real stack while every test was green.
  def test_describing_a_change_set_that_is_not_there_raises_the_typed_error
    cfn.raw.stub_responses(:describe_change_set,
      Aws::CloudFormation::Errors::ChangeSetNotFound.new(nil, "ChangeSet [ruby-cdk-deploy-change-set] does not exist"))

    error = assert_raises(RubyCdk::ChangeSetNotFound) { cfn.describe_change_set("blog", "ruby-cdk-deploy-change-set") }

    assert_match(/ChangeSet \[ruby-cdk-deploy-change-set\] does not exist/, error.message)
    assert_kind_of RubyCdk::PreconditionError, error
  end

  def test_deleting_a_change_set_that_is_not_there_is_left_to_cloudformation
    cfn.raw.stub_responses(:delete_change_set, {})

    assert_nil cfn.delete_change_set("blog", "ruby-cdk-deploy-change-set")
    assert_equal "ruby-cdk-deploy-change-set", sent(cfn, :delete_change_set)[:change_set_name]
  end

  def test_a_change_set_is_created_with_what_cloudformation_takes
    cfn.raw.stub_responses(:create_change_set, { id: CHANGE_SET_ID, stack_id: STACK_ID })

    answer = cfn.create_change_set("blog", "ruby-cdk-deploy-change-set", template: "{}", change_set_type: :create,
      parameters: [ { parameter_key: "Env", parameter_value: "prod" } ], tags: [ { key: "Team", value: "a" } ],
      capabilities: %w[CAPABILITY_IAM], on_stack_failure: :delete)

    assert_equal CHANGE_SET_ID, answer.id
    assert_equal(
      { stack_name: "blog", change_set_name: "ruby-cdk-deploy-change-set", template_body: "{}", change_set_type: "CREATE",
        parameters: [ { parameter_key: "Env", parameter_value: "prod" } ], tags: [ { key: "Team", value: "a" } ],
        capabilities: %w[CAPABILITY_IAM], on_stack_failure: "DELETE", import_existing_resources: false },
      sent(cfn, :create_change_set)
    )
  end

  def test_an_update_carries_no_on_stack_failure
    cfn.raw.stub_responses(:create_change_set, { id: CHANGE_SET_ID, stack_id: STACK_ID })

    cfn.create_change_set("blog", "cs", template: "{}", change_set_type: "update",
      parameters: [ { "parameter_key" => "Env", "parameter_value" => "prod" } ], tags: [], capabilities: [])

    request = sent(cfn, :create_change_set)
    assert_equal "UPDATE", request[:change_set_type]
    refute request.key?(:on_stack_failure)
    assert_equal [ { parameter_key: "Env", parameter_value: "prod" } ], request[:parameters], "either kind of key is taken"
  end

  # A template placed in the bucket goes by its URL, and the body never goes
  # alongside it (architecture §8).
  def test_a_change_set_with_a_template_url_sends_no_template_body
    cfn.raw.stub_responses(:create_change_set, { id: CHANGE_SET_ID, stack_id: STACK_ID })
    url = "https://ruby-cdk-assets-111122223333-eu-west-1.s3.eu-west-1.amazonaws.com/templates/blog/abc.json"

    cfn.create_change_set("blog", "cs", template: nil, change_set_type: :create, parameters: [], tags: [], capabilities: [],
      template_url: url)

    request = sent(cfn, :create_change_set)
    assert_equal url, request[:template_url]
    refute request.key?(:template_body), "CloudFormation takes one of the two, never both"
  end

  def test_notification_arns_go_on_the_change_set_and_are_left_out_when_not_given
    cfn.raw.stub_responses(:create_change_set, { id: CHANGE_SET_ID, stack_id: STACK_ID })
    arns = [ "arn:aws:sns:eu-west-1:#{ACCOUNT}:Topic" ]

    cfn.create_change_set("blog", "cs", template: "{}", change_set_type: :create, parameters: [], tags: [], capabilities: [],
      notification_arns: arns)
    assert_equal arns, sent(cfn, :create_change_set)[:notification_arns]

    cfn.create_change_set("blog", "cs", template: "{}", change_set_type: :create, parameters: [], tags: [], capabilities: [],
      notification_arns: nil)
    refute sent(cfn, :create_change_set).key?(:notification_arns), "nil is the field not given: the stack's own stay"
  end

  def test_notification_arns_go_on_the_direct_update_too
    cfn.raw.stub_responses(:update_stack, { stack_id: STACK_ID })
    arns = [ "arn:aws:sns:eu-west-1:#{ACCOUNT}:Topic" ]

    cfn.update_stack("blog", template: "{}", parameters: [], tags: [], capabilities: [], notification_arns: arns)

    assert_equal arns, sent(cfn, :update_stack)[:notification_arns]
  end

  # The rollback configuration of the request, as the CDK's conversion names
  # it: every trigger a metric alarm (RollbackTriggerType.ALARM is the
  # default its command line leaves everything at).
  def test_a_rollback_configuration_goes_on_the_change_set_with_its_triggers_typed
    cfn.raw.stub_responses(:create_change_set, { id: CHANGE_SET_ID, stack_id: STACK_ID })
    config = D::RollbackConfiguration.new(
      triggers: [ "arn:aws:cloudwatch:eu-west-1:#{ACCOUNT}:alarm:High", "arn:aws:cloudwatch:eu-west-1:#{ACCOUNT}:alarm:Low" ],
      monitoring_time_in_minutes: 10
    )

    cfn.create_change_set("blog", "cs", template: "{}", change_set_type: :update, parameters: [], tags: [], capabilities: [],
      rollback_configuration: config)

    assert_equal(
      { rollback_triggers: [
        { arn: "arn:aws:cloudwatch:eu-west-1:#{ACCOUNT}:alarm:High", type: "AWS::CloudWatch::Alarm" },
        { arn: "arn:aws:cloudwatch:eu-west-1:#{ACCOUNT}:alarm:Low", type: "AWS::CloudWatch::Alarm" }
      ], monitoring_time_in_minutes: 10 },
      sent(cfn, :create_change_set)[:rollback_configuration]
    )
  end

  def test_a_rollback_configuration_goes_on_the_direct_update_too
    cfn.raw.stub_responses(:update_stack, { stack_id: STACK_ID })
    config = D::RollbackConfiguration.new(triggers: [], monitoring_time_in_minutes: nil)

    cfn.update_stack("blog", template: "{}", parameters: [], tags: [], capabilities: [], rollback_configuration: config)

    assert_equal({ rollback_triggers: [], monitoring_time_in_minutes: nil }, sent(cfn, :update_stack)[:rollback_configuration])
  end

  def test_no_rollback_configuration_is_no_field_on_the_request
    cfn.raw.stub_responses(:create_change_set, { id: CHANGE_SET_ID, stack_id: STACK_ID })

    cfn.create_change_set("blog", "cs", template: "{}", change_set_type: :create, parameters: [], tags: [], capabilities: [],
      rollback_configuration: nil)

    refute sent(cfn, :create_change_set).key?(:rollback_configuration), "the triggers the stack has are left alone"
  end

  # ImportExistingResources is named on every change set, false included, as
  # the CDK names it (deploy-stack.ts:640).
  def test_import_existing_resources_is_always_on_the_change_set
    cfn.raw.stub_responses(:create_change_set, { id: CHANGE_SET_ID, stack_id: STACK_ID })

    cfn.create_change_set("blog", "cs", template: "{}", change_set_type: :create, parameters: [], tags: [], capabilities: [])
    assert_equal false, sent(cfn, :create_change_set)[:import_existing_resources]

    cfn.create_change_set("blog", "cs", template: "{}", change_set_type: :update, parameters: [], tags: [], capabilities: [],
      import_existing_resources: true)
    assert_equal true, sent(cfn, :create_change_set)[:import_existing_resources]
  end

  def test_import_existing_resources_is_never_on_the_direct_update
    cfn.raw.stub_responses(:update_stack, { stack_id: STACK_ID })

    cfn.update_stack("blog", template: "{}", parameters: [], tags: [], capabilities: [])

    refute sent(cfn, :update_stack).key?(:import_existing_resources), "the CDK's UpdateStack carries no such field"
  end

  def test_a_stack_s_description_carries_its_notification_arns
    stub_stack(notification_arns: [ "arn:aws:sns:eu-west-1:#{ACCOUNT}:Topic" ])

    assert_equal [ "arn:aws:sns:eu-west-1:#{ACCOUNT}:Topic" ], cfn.stack_info("blog").notification_arns
  end

  def test_a_stack_s_description_carries_its_rollback_configuration
    stub_stack(rollback_configuration: {
      rollback_triggers: [ { arn: "arn:aws:cloudwatch:eu-west-1:#{ACCOUNT}:alarm:High", type: "AWS::CloudWatch::Alarm" } ],
      monitoring_time_in_minutes: 10
    })

    assert_equal D::RollbackConfiguration.new(
      triggers: [ D::RollbackTrigger.new(arn: "arn:aws:cloudwatch:eu-west-1:#{ACCOUNT}:alarm:High", type: "AWS::CloudWatch::Alarm") ],
      monitoring_time_in_minutes: 10
    ), cfn.stack_info("blog").rollback_configuration
  end

  # --- the direct update of --hotswap

  def test_the_direct_update_carries_the_template_parameters_tags_and_capabilities
    cfn.raw.stub_responses(:update_stack, { stack_id: STACK_ID })

    answer = cfn.update_stack("blog", template: "{}", parameters: [ { parameter_key: "Env", parameter_value: "prod" } ],
      tags: [ { key: "Team", value: "a" } ], capabilities: %w[CAPABILITY_IAM])

    assert_nil answer
    assert_equal(
      { stack_name: "blog", template_body: "{}", parameters: [ { parameter_key: "Env", parameter_value: "prod" } ],
        tags: [ { key: "Team", value: "a" } ], capabilities: %w[CAPABILITY_IAM] },
      sent(cfn, :update_stack)
    )
  end

  def test_a_direct_update_with_a_template_url_sends_no_template_body
    cfn.raw.stub_responses(:update_stack, { stack_id: STACK_ID })
    url = "https://ruby-cdk-assets-111122223333-eu-west-1.s3.eu-west-1.amazonaws.com/templates/blog/abc.json"

    cfn.update_stack("blog", template: nil, parameters: [], tags: [], capabilities: [], template_url: url)

    request = sent(cfn, :update_stack)
    assert_equal url, request[:template_url]
    refute request.key?(:template_body), "CloudFormation takes one of the two, never both"
  end

  def test_a_refused_direct_update_is_a_request_failure_with_its_code
    cfn.raw.stub_responses(:update_stack, answered(ValidationError, "No updates are to be performed."))

    error = assert_raises(S::RequestFailed) do
      cfn.update_stack("blog", template: "{}", parameters: [], tags: [], capabilities: [])
    end

    assert_equal "ValidationError", error.code
    assert_includes error.message, "No updates are to be performed."
  end

  # A NoEcho parameter comes back masked, so it is not re-sent: the request
  # asks CloudFormation to keep the deployed value (UsePreviousValue).
  def test_a_parameter_without_a_value_is_sent_as_the_previous_one
    cfn.raw.stub_responses(:create_change_set, { id: CHANGE_SET_ID, stack_id: STACK_ID })

    cfn.create_change_set("blog", "cs", template: "{}", change_set_type: :update,
      parameters: [ { parameter_key: "Pass", use_previous_value: true }, { parameter_key: "Env", parameter_value: "prod" } ],
      tags: [], capabilities: [])

    assert_equal(
      [ { parameter_key: "Pass", use_previous_value: true }, { parameter_key: "Env", parameter_value: "prod" } ],
      sent(cfn, :create_change_set)[:parameters]
    )
  end

  def test_a_refused_change_set_is_the_rejection_and_any_other_failure_is_a_failure
    cfn.raw.stub_responses(:create_change_set, answered(ValidationError, "Template format error"))
    rejected = assert_raises(RubyCdk::ChangeSetRejected) { cfn.create_change_set("blog", "cs", template: "{}", change_set_type: :create, parameters: [], tags: [], capabilities: []) }
    assert_match(/ValidationError: Template format error/, rejected.message)
    refute_kind_of RubyCdk::PreconditionError, rejected, "it is exit 3, not exit 1"

    [ [ Aws::CloudFormation::Errors::AccessDenied, "not allowed" ], [ Aws::CloudFormation::Errors::LimitExceededException, "quota" ] ].each do |klass, message|
      cfn.raw.stub_responses(:create_change_set, answered(klass, message))
      failure = assert_raises(RubyCdk::PreconditionError, klass.name) do
        cfn.create_change_set("blog", "cs", template: "{}", change_set_type: :create, parameters: [], tags: [], capabilities: [])
      end
      refute_kind_of RubyCdk::ChangeSetRejected, failure
    end
  end

  def test_a_change_set_is_described_with_every_page_of_its_changes
    detail = [ { target: { attribute: "Properties", name: "Timeout", requires_recreation: "Never", path: "" } } ]
    cfn.raw.stub_responses(:describe_change_set, [
      { change_set_id: CHANGE_SET_ID, stack_id: STACK_ID, status: "CREATE_COMPLETE", status_reason: nil,
        execution_status: "AVAILABLE", changes: [ { type: "Resource", resource_change: { action: "Add", logical_resource_id: "Bucket",
          resource_type: "AWS::S3::Bucket", replacement: "False", details: detail } } ], next_token: "next" },
      { change_set_id: CHANGE_SET_ID, stack_id: STACK_ID, status: "CREATE_COMPLETE", execution_status: "AVAILABLE",
        changes: [ { type: "Resource", resource_change: { action: "Remove", logical_resource_id: "Old", resource_type: "AWS::SQS::Queue",
          replacement: nil, details: nil } } ] }
    ])

    answer = cfn.describe_change_set("blog", CHANGE_SET_ID)

    assert_equal CHANGE_SET_ID, answer.id
    assert_equal "CREATE_COMPLETE", answer.status
    assert_equal "AVAILABLE", answer.execution_status
    assert_equal %w[Add Remove], answer.changes.map(&:action)
    assert_equal %w[Bucket Old], answer.changes.map(&:logical_id)
    assert_equal "False", answer.changes.first.replacement
    assert_equal [ { target: { attribute: "Properties", name: "Timeout", requires_recreation: "Never", path: "" } } ],
      answer.changes.first.detail, "a plain Hash all the way down, in the shape the SDK names things"
    assert_equal [], answer.changes.last.detail, "no detail is an empty list, as the SDK answers it"
    assert_equal 2, cfn.raw.api_requests.count { |request| request[:operation_name] == :describe_change_set }
    assert_equal "next", cfn.raw.api_requests.select { |request| request[:operation_name] == :describe_change_set }.last[:params][:next_token]
  end

  def test_execution_sends_what_the_engine_asks_and_nothing_that_would_conflict
    cfn.raw.stub_responses(:execute_change_set, {})

    assert_nil cfn.execute_change_set(STACK_ID, CHANGE_SET_ID, disable_rollback: false, retain_except_on_create: true)

    request = sent(cfn, :execute_change_set)
    assert_equal STACK_ID, request[:stack_name]
    assert_equal CHANGE_SET_ID, request[:change_set_name]
    refute request.key?(:disable_rollback), "a creation carries OnStackFailure instead"
    assert_equal true, request[:retain_except_on_create]

    cfn.execute_change_set(STACK_ID, CHANGE_SET_ID, disable_rollback: true, retain_except_on_create: true)
    assert_equal true, sent(cfn, :execute_change_set)[:disable_rollback]
  end

  def test_a_refused_execution_is_the_rejection
    cfn.raw.stub_responses(:execute_change_set, answered(Aws::CloudFormation::Errors::InvalidChangeSetStatusException, "not now"))

    error = assert_raises(RubyCdk::ChangeSetRejected) { cfn.execute_change_set(STACK_ID, CHANGE_SET_ID) }

    assert_match(/not now/, error.message)
  end

  def test_the_simple_calls_send_what_they_are_given
    cfn.raw.stub_responses(:delete_change_set, {})
    cfn.raw.stub_responses(:delete_stack, {})
    cfn.raw.stub_responses(:update_termination_protection, { stack_id: STACK_ID })

    assert_nil cfn.delete_change_set("blog", CHANGE_SET_ID)
    assert_equal({ stack_name: "blog", change_set_name: CHANGE_SET_ID }, sent(cfn, :delete_change_set))
    assert_nil cfn.delete_stack(STACK_ID)
    assert_equal({ stack_name: STACK_ID }, sent(cfn, :delete_stack))
    assert_nil cfn.update_termination_protection(STACK_ID, enabled: true)
    assert_equal({ stack_name: STACK_ID, enable_termination_protection: true }, sent(cfn, :update_termination_protection))
  end

  def test_a_template_and_a_stack_that_has_none
    cfn.raw.stub_responses(:get_template, { template_body: "{}" })
    assert_equal "{}", cfn.get_template("blog")

    cfn.raw.stub_responses(:get_template, answered(ValidationError, "Template does not exist for stack blog"))
    assert_nil cfn.get_template("blog"), "a stack waiting in REVIEW_IN_PROGRESS has no template yet"
  end

  # --- events

  def stack_event(status, seconds_ago:, reason: nil)
    { stack_id: STACK_ID, event_id: "event-#{status}-#{seconds_ago}", stack_name: "blog", logical_resource_id: "Bucket",
      resource_type: "AWS::S3::Bucket", timestamp: Time.now - seconds_ago, resource_status: status, resource_status_reason: reason }
  end

  def test_events_are_the_ones_after_the_moment_oldest_first
    cfn.raw.stub_responses(:describe_stack_events,
      { stack_events: [ stack_event("CREATE_COMPLETE", seconds_ago: 0), stack_event("CREATE_IN_PROGRESS", seconds_ago: 2),
        stack_event("UPDATE_COMPLETE", seconds_ago: 3_600) ] })

    events = cfn.events(STACK_ID, after: nil)

    assert_equal %w[CREATE_IN_PROGRESS CREATE_COMPLETE], events.map(&:resource_status), "an hour ago is before the moment; two seconds is within its clock allowance"
    assert_equal [ "Bucket", "AWS::S3::Bucket" ], [ events.first.logical_id, events.first.resource_type ]
    assert_in_delta Time.now - 2, events.first.timestamp, 1
  end

  def test_events_after_a_moment_that_is_given
    cfn.raw.stub_responses(:describe_stack_events,
      { stack_events: [ stack_event("CREATE_COMPLETE", seconds_ago: 0), stack_event("CREATE_FAILED", seconds_ago: 5, reason: "why"),
        stack_event("CREATE_IN_PROGRESS", seconds_ago: 10) ] })

    events = cfn.events(STACK_ID, after: Time.now - 7)

    assert_equal %w[CREATE_FAILED CREATE_COMPLETE], events.map(&:resource_status)
    assert_equal "why", events.first.status_reason
  end

  def test_events_are_read_page_by_page_until_the_moment
    cfn.raw.stub_responses(:describe_stack_events, [
      { stack_events: [ stack_event("CREATE_COMPLETE", seconds_ago: 0) ], next_token: "next" },
      { stack_events: [ stack_event("CREATE_IN_PROGRESS", seconds_ago: 3), stack_event("UPDATE_COMPLETE", seconds_ago: 86_400) ] }
    ])

    assert_equal %w[CREATE_IN_PROGRESS CREATE_COMPLETE], cfn.events(STACK_ID, after: nil).map(&:resource_status)
    assert_equal 2, cfn.raw.api_requests.count { |request| request[:operation_name] == :describe_stack_events }
  end

  def test_the_events_of_the_early_validation
    cfn.raw.stub_responses(:describe_events, { operation_events: [
      { event_id: "e1", stack_id: STACK_ID, operation_type: "CREATE_STACK", event_type: "VALIDATION_ERROR",
        logical_resource_id: "Bucket", resource_type: "AWS::S3::Buket", timestamp: Time.utc(2026, 1, 1, 12, 0, 2),
        validation_name: "aws:earlyValidation:resourceType", validation_status: "FAILED", validation_status_reason: "Unknown resource type" },
      { event_id: "e2", stack_id: STACK_ID, event_type: "PROVISIONING_ERROR", logical_resource_id: "Bucket", resource_type: "AWS::S3::Bucket",
        timestamp: Time.utc(2026, 1, 1, 12, 0, 1), resource_status: "CREATE_FAILED", resource_status_reason: "quota" }
    ] })

    events = cfn.operation_events("blog", CHANGE_SET_ID)

    assert_equal [ "quota", "aws:earlyValidation:resourceType: Unknown resource type" ], events.map(&:status_reason)
    assert_equal Time.utc(2026, 1, 1, 12, 0, 1), events.first.timestamp, "oldest first"
    assert_equal({ stack_name: "blog", change_set_name: CHANGE_SET_ID, filters: { failed_events: true } }, sent(cfn, :describe_events))
  end

  # --- lists

  def test_stacks_are_listed_page_by_page_without_the_deleted_ones
    summary = lambda { |name, status, id|
      { stack_name: name, stack_id: id, stack_status: status, creation_time: Time.utc(2026, 1, 1), stack_status_reason: nil }
    }
    cfn.raw.stub_responses(:list_stacks, [
      { stack_summaries: [ summary.call("blog", "CREATE_COMPLETE", "arn:blog"), summary.call("gone", "DELETE_COMPLETE", "arn:gone") ],
        next_token: "next" },
      { stack_summaries: [ summary.call("ruby-cdk-it-x", "ROLLBACK_COMPLETE", "arn:it") ] }
    ])

    listed = cfn.list_stacks

    assert_equal [ RubyCdk::Deploy::ListedStack.new(name: "blog", id: "arn:blog", status: "CREATE_COMPLETE"),
      RubyCdk::Deploy::ListedStack.new(name: "ruby-cdk-it-x", id: "arn:it", status: "ROLLBACK_COMPLETE") ], listed
    pages = cfn.raw.api_requests.select { |request| request[:operation_name] == :list_stacks }
    assert_equal [ {}, { next_token: "next" } ], pages.map { |request| request[:params] }
  end

  def test_resources_are_listed_page_by_page
    resource = lambda { |id, status, physical|
      { logical_resource_id: id, physical_resource_id: physical, resource_type: "AWS::S3::Bucket", last_updated_timestamp: Time.utc(2026, 1, 1),
        resource_status: status, resource_status_reason: nil }
    }
    cfn.raw.stub_responses(:list_stack_resources, [
      { stack_resource_summaries: [ resource.call("Bucket", "CREATE_COMPLETE", "data") ], next_token: "next" },
      { stack_resource_summaries: [ resource.call("Old", "DELETE_FAILED", nil) ] }
    ])

    assert_equal [ RubyCdk::Deploy::StackResource.new(logical_id: "Bucket", status: "CREATE_COMPLETE", physical_id: "data"),
      RubyCdk::Deploy::StackResource.new(logical_id: "Old", status: "DELETE_FAILED", physical_id: nil) ], cfn.list_resources(STACK_ID)
  end

  # --- identity

  def test_identity_is_asked_of_sts_with_the_clients_own_region_and_credentials
    cfn.sts.stub_responses(:get_caller_identity, { account: ACCOUNT, arn: "arn:aws:iam::#{ACCOUNT}:user/deployer", user_id: "AIDAEXAMPLE" })

    who = cfn.resolve_identity

    assert_equal RubyCdk::Deploy::Identity.new(account: ACCOUNT, region: "eu-west-1", arn: "arn:aws:iam::#{ACCOUNT}:user/deployer"), who
    assert_equal "eu-west-1", cfn.sts.config.region
    assert_equal "stub", cfn.sts.config.credentials.access_key_id, "the same credentials as the client, so a test stubs both"
  end

  def test_an_identity_that_cannot_be_resolved_is_refused_with_the_way_forward
    cfn.sts.stub_responses(:get_caller_identity, "AccessDenied")

    error = assert_raises(RubyCdk::PreconditionError) { cfn.resolve_identity }

    assert_match(/No account could be resolved from the credentials.*AccessDenied/, error.message)
    assert_match(/--profile NAME, --region NAME/, error.message)
    assert_match(/Nothing was changed/, error.message)
  end

  # --- the object store

  def http(status)
    { status_code: status, headers: {}, body: "" }
  end

  def test_the_owner_of_a_bucket_by_what_s3_answers
    [ [ 200, :mine ], [ 404, :absent ], [ 403, :foreign ] ].each do |status, state|
      store.raw.stub_responses(:head_bucket, http(status))

      assert_equal state, store.bucket_state("ruby-cdk-assets-#{ACCOUNT}-eu-west-1", expected_owner: ACCOUNT), status.to_s
      assert_equal ACCOUNT, sent(store, :head_bucket)[:expected_bucket_owner], "every call names the owner"
    end
  end

  def test_an_answer_that_is_not_about_the_owner_is_a_failure
    store.raw.stub_responses(:head_bucket, http(400))

    error = assert_raises(RubyCdk::PreconditionError) { store.bucket_state("NOT A BUCKET NAME", expected_owner: ACCOUNT) }

    assert_match(/S3/, error.message)
  end

  def test_whether_an_object_is_there
    store.raw.stub_responses(:head_bucket, http(200))
    store.raw.stub_responses(:head_object, http(200))
    assert store.object_exists?("assets", "abc.zip", expected_owner: ACCOUNT)
    assert_equal ACCOUNT, sent(store, :head_object)[:expected_bucket_owner]

    store.raw.stub_responses(:head_object, http(404))
    refute store.object_exists?("assets", "abc.zip", expected_owner: ACCOUNT)

    store.raw.stub_responses(:head_object, http(403))
    error = assert_raises(RubyCdk::PreconditionError) { store.object_exists?("assets", "abc.zip", expected_owner: ACCOUNT) }
    assert_match(/belongs to another account than #{ACCOUNT}.*403 Forbidden/, error.message,
      "a bucket that is not ours raises; a false would read as not uploaded yet")
  end

  def test_put_sends_what_the_cdks_publisher_sends
    store.raw.stub_responses(:put_object, {})

    assert_nil store.put("assets", "abc.zip", body: "zip-bytes", expected_owner: ACCOUNT)

    request = sent(store, :put_object)
    assert_equal ACCOUNT, request[:expected_bucket_owner]
    assert_equal "AES256", request[:server_side_encryption]
    assert_equal "SHA256", request[:checksum_algorithm]
    assert_equal "application/zip", request[:content_type]
    assert_equal "zip-bytes", request[:body]

    store.put("assets", "templates/blog/123.json", body: "{}", expected_owner: ACCOUNT)
    assert_equal "application/json", sent(store, :put_object)[:content_type]
    store.put("assets", "something.else", body: "x", expected_owner: ACCOUNT)
    assert_equal "application/octet-stream", sent(store, :put_object)[:content_type]
  end

  def test_a_put_the_bucket_refuses_is_a_failure
    store.raw.stub_responses(:put_object, "NoSuchBucket")

    error = assert_raises(RubyCdk::PreconditionError) { store.put("nowhere", "abc.zip", body: "x", expected_owner: ACCOUNT) }

    assert_equal "NoSuchBucket", error.code

    store.raw.stub_responses(:put_object, "AccessDenied")
    refused = assert_raises(RubyCdk::PreconditionError) { store.put("theirs", "abc.zip", body: "x", expected_owner: ACCOUNT) }
    assert_match(/belongs to another account than #{ACCOUNT}, or these credentials may not touch it/, refused.message)
    assert_match(/Nothing was uploaded/, refused.message)
  end

  # --- the address the store would serve an object back from

  # The URL the change set carries as TemplateURL: the origin of the endpoint
  # the client was built with, then bucket and key, the CDK's shape
  # (template-body-parameter.ts, restUrlFromManifest).
  def test_the_object_url_is_the_clients_own_endpoint_with_the_object_on_the_path
    assert_equal "https://s3.eu-west-1.amazonaws.com/assets/templates/blog/123.json", store.object_url("assets", "templates/blog/123.json")
  end

  def test_an_endpoint_overridden_client_names_the_override_in_the_url
    with_env("AWS_ENDPOINT_URL_S3" => "http://localhost:4566", "AWS_ENDPOINT_URL" => nil) do
      emulated = S.object_store(region: "eu-west-1", credentials: STUB, stub_responses: true)

      assert_equal "http://localhost:4566/assets/abc.zip", emulated.object_url("assets", "abc.zip")
    end
  end

  # --- when AWS cannot be reached, or the credentials cannot be found

  def test_a_client_is_never_built_without_a_region
    error = assert_raises(RubyCdk::PreconditionError) { S.cfn_client(region: nil, credentials: STUB, stub_responses: true) }

    assert_match(/does not accept the region nil.*--region NAME/, error.message)
  end

  def test_aws_that_cannot_be_reached_is_a_failure_that_says_so
    cfn.raw.stub_responses(:describe_stacks, Seahorse::Client::NetworkingError.new(SocketError.new("connection refused")))

    error = assert_raises(RubyCdk::PreconditionError) { cfn.stack_state("blog") }

    assert_match(/AWS could not be reached \(connection refused\)/, error.message)
    assert_nil error.code, "there was no answer"
  end

  def test_credentials_that_cannot_be_found_are_a_failure_that_says_so
    cfn.raw.stub_responses(:describe_stacks, Aws::Errors::NoSuchProfileError.new)

    error = assert_raises(RubyCdk::PreconditionError) { cfn.stack_state("blog") }

    assert_match(/credentials could not be found or used \(NoSuchProfileError/, error.message)
  end

  def test_an_error_the_sdk_does_not_document_is_not_disguised
    cfn.raw.stub_responses(:describe_stacks, ->(_context) { raise ArgumentError, "a bug of ours" })

    error = assert_raises(ArgumentError) { cfn.stack_state("blog") }

    assert_equal "a bug of ours", error.message, "a bug is reported as the bug it is"
  end

  def test_the_events_of_a_stack_that_is_gone_are_none
    cfn.raw.stub_responses(:describe_stack_events, answered(ValidationError, "Stack with id blog does not exist"))

    assert_equal [], cfn.events("blog", after: nil)

    cfn.raw.stub_responses(:describe_stack_events, answered(ValidationError, "1 validation error detected"))
    assert_raises(RubyCdk::PreconditionError) { cfn.events("blog", after: nil) }
  end

  def test_a_bucket_that_cannot_be_asked_about_is_a_failure_that_says_so
    store.raw.stub_responses(:head_bucket, Seahorse::Client::NetworkingError.new(SocketError.new("connection refused")))

    error = assert_raises(RubyCdk::PreconditionError) { store.bucket_state("assets", expected_owner: ACCOUNT) }

    assert_match(/AWS could not be reached/, error.message)
  end

  def test_a_shared_config_that_cannot_be_read_is_a_failure_that_names_the_region_option
    file = Tempfile.new("ruby-cdk-config-binary")
    file.binmode
    file.write("\x00\x01\xFF\xFE not text".b)
    file.close
    with_env("AWS_CONFIG_FILE" => file.path, "AWS_SHARED_CREDENTIALS_FILE" => "/dev/null", "AWS_SDK_CONFIG_OPT_OUT" => nil,
      "AWS_REGION" => nil, "AMAZON_REGION" => nil, "AWS_DEFAULT_REGION" => nil) do
      error = assert_raises(RubyCdk::PreconditionError) { S.resolve_region(profile: nil, region: nil) }

      assert_match(/shared config file could not be read for a region/, error.message)
      assert_match(/--region NAME/, error.message)
    end
  ensure
    file&.unlink
  end

  def test_the_adapters_answer_every_method_of_their_ports
    { RubyCdk::Deploy::CfnClient => S::CloudFormationClient, RubyCdk::Deploy::ObjectStore => S::ObjectStoreClient }.each do |port, answers|
      port.public_instance_methods(false).each do |name|
        assert answers.method_defined?(name), "#{answers} does not answer #{name}"
        refute_equal port, answers.instance_method(name).owner, "#{answers}##{name} is only the port's refusal"
      end
    end
  end

  # --- drift detection

  def test_detect_stack_drift_sends_stack_name_and_answers_detection_id
    cfn.raw.stub_responses(:detect_stack_drift, { stack_drift_detection_id: "drift-id-1" })

    assert_equal "drift-id-1", cfn.detect_stack_drift("blog")
    assert_equal({ stack_name: "blog" }, sent(cfn, :detect_stack_drift))
  end

  def test_describe_stack_drift_detection_status_maps_the_response
    cfn.raw.stub_responses(:describe_stack_drift_detection_status, {
      stack_id: STACK_ID,
      stack_drift_detection_id: "drift-id-1",
      detection_status: "DETECTION_COMPLETE",
      stack_drift_status: "DRIFTED",
      detection_status_reason: "1 resource drifted",
      timestamp: Time.utc(2026, 1, 1)
    })

    status = cfn.describe_stack_drift_detection_status("drift-id-1")

    assert_equal({ stack_drift_detection_id: "drift-id-1" }, sent(cfn, :describe_stack_drift_detection_status))
    assert_equal "DETECTION_COMPLETE", status.detection_status
    assert_equal "DRIFTED", status.stack_drift_status
    assert_equal "1 resource drifted", status.status_reason
  end

  def test_describe_stack_resource_drifts_pages_through_empty_intermediate_pages_and_maps_differences
    now = Time.utc(2026, 1, 1)
    cfn.raw.stub_responses(:describe_stack_resource_drifts, [
      {
        stack_resource_drifts: [
          {
            stack_id: STACK_ID,
            logical_resource_id: "Bucket",
            physical_resource_id: "my-bucket",
            resource_type: "AWS::S3::Bucket",
            stack_resource_drift_status: "MODIFIED",
            property_differences: [
              { property_path: "/BucketName", expected_value: "old", actual_value: "new", difference_type: "NOT_EQUAL" }
            ],
            timestamp: now
          }
        ],
        next_token: "page-2"
      },
      {
        stack_resource_drifts: [],
        next_token: "page-3"
      },
      {
        stack_resource_drifts: [
          {
            stack_id: STACK_ID,
            logical_resource_id: "Role",
            physical_resource_id: "my-role",
            resource_type: "AWS::IAM::Role",
            stack_resource_drift_status: "UNKNOWN",
            drift_status_reason: "AccessDenied",
            timestamp: now
          }
        ]
      }
    ])

    drifts = cfn.describe_stack_resource_drifts("blog")

    requests = cfn.raw.api_requests.select { |request| request[:operation_name] == :describe_stack_resource_drifts }
    assert_equal [
      { stack_name: "blog" },
      { stack_name: "blog", next_token: "page-2" },
      { stack_name: "blog", next_token: "page-3" }
    ], requests.map { |request| request[:params] }

    assert_equal %w[Bucket Role], drifts.map(&:logical_id)
    assert_equal "MODIFIED", drifts.first.status
    assert_equal "/BucketName", drifts.first.property_differences.first.property_path
    assert_equal "old", drifts.first.property_differences.first.expected_value
    assert_equal "new", drifts.first.property_differences.first.actual_value
    assert_equal "NOT_EQUAL", drifts.first.property_differences.first.difference_type
    assert_equal "UNKNOWN", drifts.last.status
    assert_equal "AccessDenied", drifts.last.status_reason
  end

  def test_describe_stack_resource_drifts_propagates_errors_from_later_pages
    cfn.raw.stub_responses(:describe_stack_resource_drifts, [
      { stack_resource_drifts: [], next_token: "page-2" },
      answered(ValidationError, "Throttling on page 2")
    ])

    error = assert_raises(RubyCdk::PreconditionError) { cfn.describe_stack_resource_drifts("blog") }
    assert_match(/Throttling on page 2/, error.message)
  end

  def test_resource_identifier_summaries_splits_compound_identifier_sets
    cfn.raw.stub_responses(:get_template_summary, {
      resource_identifier_summaries: [
        { resource_type: "AWS::SQS::Queue", resource_identifiers: [ "QueueUrl" ] },
        { resource_type: "AWS::Route53::RecordSet", resource_identifiers: [ "HostedZoneId,Name" ] }
      ]
    })

    summaries = cfn.resource_identifier_summaries('{"Resources":{}}')

    assert_equal [ "AWS::SQS::Queue", "AWS::Route53::RecordSet" ], summaries.map(&:type)
    assert_equal [ [ "QueueUrl" ] ], summaries.first.identifier_sets
    assert_equal [ %w[HostedZoneId Name] ], summaries.last.identifier_sets
  end

  def test_create_change_set_passes_resources_to_import_pairs
    cfn.raw.stub_responses(:create_change_set, { id: "arn:aws:cloudformation:eu-west-1:111122223333:changeSet/imp/1" })
    to_import = [
      D::ResourceToImport.new(logical_resource_id: "Queue", resource_type: "AWS::SQS::Queue",
        resource_identifier: { "QueueName" => "my-queue" })
    ]

    cfn.create_change_set("blog", "imp", template: '{"Resources":{}}', change_set_type: :import,
      parameters: [], tags: [], capabilities: [], resources_to_import: to_import)

    sent = cfn.raw.api_requests.last[:params][:resources_to_import]
    assert_equal [ { logical_resource_id: "Queue", resource_type: "AWS::SQS::Queue",
      resource_identifier: { "QueueName" => "my-queue" } } ], sent
  end
end
