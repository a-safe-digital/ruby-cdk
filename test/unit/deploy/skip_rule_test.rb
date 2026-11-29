# frozen_string_literal: true

require "test_helper"
require "fileutils"
require_relative "../../support/deploy_fixtures"

# Unchanged means skipped, as in the CDK (architecture section 9): when the stack
# is stable and its deployed template, parameters and tags equal the local ones,
# no change set is created and the outputs are printed. --force deploys anyway,
# and --no-execute always creates a change set.
class DeploySkipRuleTest < Minitest::Test
  include DeployFixtures
  D = RubyCdk::Deploy

  OUTPUTS = { "Url" => "https://example.invalid" }.freeze
  SKIPPED = %i[stack_state stack_info stack_parameters get_template stack_tags].freeze

  # A client whose stack was deployed with the template and is stable.
  def deployed(body: TEMPLATE, parameters: {}, tags: [])
    client = D::Fakes::CfnClient.new
    client.stack("blog", template: body, parameters: parameters, tags: tags, outputs: OUTPUTS)
    client
  end

  def test_an_unchanged_stack_is_skipped_and_its_outputs_are_printed
    client = deployed
    out = D::Fakes::Output.new

    result = deploy(client, out, options: unattended)

    assert_equal :no_changes, result.outcome
    assert_equal 0, result.exit_code
    assert_equal client.stack_record("blog").id, result.stack_id
    assert_equal OUTPUTS, result.outputs
    assert_equal SKIPPED, client.operations
    assert_equal [ OUTPUTS ], out.shown_outputs
    assert_empty out.questions
  end

  def test_force_deploys_an_unchanged_stack_and_cloudformation_refuses_the_empty_change_set
    client = deployed
    out = D::Fakes::Output.new

    result = deploy(client, out, options: unattended(force: true))

    assert_equal :update, client.kwargs_of(:create_change_set).first[:change_set_type], "a forced deploy does not even look"
    refute_includes client.operations, :get_template
    # CloudFormation refuses a change set that would change nothing, created
    # FAILED with the reason (the CDK's fake answers the same), and the CDK
    # answers that with a no-op and a warning about --force (deploy-stack.ts).
    assert_equal :no_changes, result.outcome
    assert_equal 0, result.exit_code
    assert out.announcements.any? { |text| text.include?("--force was given") }
    assert_empty client.change_sets, "the refused change set is deleted"
    refute_includes client.operations, :execute_change_set
  end

  def test_no_execute_always_creates_a_change_set
    client = deployed
    out = D::Fakes::Output.new

    result = deploy(client, out, options: unattended(no_execute: true))

    assert_equal :not_executed, result.outcome
    assert_equal 1, client.calls_to(:create_change_set).length
    # CloudFormation reports that even this one would change nothing; it is
    # left for the console, as the CDK leaves it (deploy-stack.ts). Only the
    # older change set of the same name was deleted, never the new one.
    assert_equal [ [ "blog", D::Deployer::CHANGE_SET_NAME ] ], client.calls_to(:delete_change_set).map(&:args)
    assert_equal 1, client.change_sets.size
    assert out.announcements.any? { |text| text.include?("would change nothing") }
  end

  def test_a_changed_template_is_deployed
    client = deployed(body: template(resources: { "Bucket" => BUCKET.merge("Properties" => { "BucketName" => "other" }) }))

    result = deploy(client, options: unattended)

    assert_equal :deployed, result.outcome
    assert_equal 1, client.calls_to(:create_change_set).length
  end

  def test_changed_parameters_are_deployed_and_unchanged_ones_are_not
    body = template(resources: { "Bucket" => BUCKET.merge("Properties" => { "BucketName" => { "Ref" => "Name" } }) },
      "Parameters" => { "Name" => { "Type" => "String", "Default" => "a" } })

    same = deployed(body: body, parameters: { "Name" => "a" })
    assert_equal :no_changes, deploy(same, body: body, options: unattended(parameters: { "Name" => "a" })).outcome

    other = deployed(body: body, parameters: { "Name" => "a" })
    assert_equal :deployed, deploy(other, body: body, options: unattended(parameters: { "Name" => "b" })).outcome
  end

  def test_changed_tags_are_deployed
    client = deployed(tags: [ { key: "Team", value: "a" } ])

    assert_equal :no_changes, deploy(client, stack: Stack.new(tags: { "Team" => "a" }), options: unattended).outcome

    client = deployed(tags: [ { key: "Team", value: "a" } ])
    result = deploy(client, stack: Stack.new(tags: { "Team" => "b" }), options: unattended)
    assert_equal :deployed, result.outcome
    assert_equal [ { key: "Team", value: "b" } ], client.kwargs_of(:create_change_set).first[:tags]
  end

  def test_the_tags_of_the_command_sit_on_top_of_the_stack_s_own
    deployed_tags = [ { key: "Team", value: "a" }, { key: "Cost", value: "x" } ]
    stack = Stack.new(tags: { "Team" => "a", "Cost" => "x" })

    assert_equal :no_changes, deploy(deployed(tags: deployed_tags), stack: stack, options: unattended).outcome

    client = deployed(tags: deployed_tags)
    result = deploy(client, stack: stack, options: unattended(tags: { "Cost" => "y" }))

    assert_equal :deployed, result.outcome
    sent = client.kwargs_of(:create_change_set).first[:tags].sort_by { |tag| tag[:key] }
    assert_equal [ { key: "Cost", value: "y" }, { key: "Team", value: "a" } ], sent
  end

  def test_a_tag_the_stack_no_longer_declares_is_a_change
    client = deployed(tags: [ { key: "Team", value: "a" }, { key: "Cost", value: "x" } ])

    assert_equal :deployed, deploy(client, stack: Stack.new(tags: { "Team" => "a" }), options: unattended).outcome
  end

  def test_tags_are_taken_as_a_hash_as_pairs_or_as_nothing
    client = deployed(tags: [ { key: "Team", value: "a" } ])
    assert_equal :no_changes, deploy(client, stack: Stack.new(tags: [ [ "Team", "a" ] ]), options: unattended).outcome,
      "written as pairs"

    client = deployed
    assert_equal :no_changes, deploy(client, stack: Stack.new(tags: nil), options: unattended).outcome, "or as nothing"

    client = deployed
    result = deploy(client, stack: Stack.new(tags: [ [ "Team", "b" ] ]), options: unattended)
    assert_equal :deployed, result.outcome
    assert_equal [ { key: "Team", value: "b" } ], client.kwargs_of(:create_change_set).first[:tags]
  end

  def test_a_template_deployed_as_yaml_is_not_trusted_to_be_unchanged
    client = deployed(body: "Resources:\n  Bucket:\n    Type: AWS::S3::Bucket\n")

    result = deploy(client, options: unattended)

    assert_equal :deployed, result.outcome, "the change set is created, and CloudFormation is asked"
  end

  def test_a_deployed_template_that_is_not_json_at_all_is_not_trusted
    [ "{not json", nil, "" ].each do |body|
      client = deployed(body: body)

      assert_equal :deployed, deploy(client, options: unattended).outcome, body.inspect
    end
  end

  def test_key_order_and_whitespace_do_not_make_a_template_different
    client = deployed(body: "{\n  \"Resources\" : { \"Bucket\" : {\"Type\" : \"AWS::S3::Bucket\" } }\n}\n")

    result = deploy(client, options: unattended)

    assert_equal :no_changes, result.outcome
  end

  def test_an_ssm_parameter_is_never_skipped_but_may_still_change_nothing
    body = template(resources: { "Bucket" => BUCKET.merge("Properties" => { "BucketName" => { "Ref" => "Name" } }) },
      "Parameters" => { "Name" => { "Type" => "AWS::SSM::Parameter::Value<String>" } })
    client = deployed(body: body, parameters: { "Name" => "/x" })

    result = deploy(client, body: body, options: unattended(parameters: { "Name" => "/x" }))

    # The skip rule does not even ask: the decision is already to deploy, and
    # the change set is what decides.
    assert_includes client.operations, :create_change_set
    # CloudFormation compares the resolved values and refuses the empty change
    # set, which is the CDK's no-op as well.
    assert_equal :no_changes, result.outcome
    assert_equal 0, result.exit_code
  end

  # DescribeStacks answers the masked value of a NoEcho parameter. It is not
  # comparable with the real one, so the parameter keeps its deployed value
  # (UsePreviousValue), as the CDK's updateExisting route does.
  def test_a_no_echo_parameter_is_sent_back_masked_and_does_not_force_a_redeploy
    body = template(resources: { "Bucket" => BUCKET.merge("Properties" => { "BucketName" => { "Ref" => "Pass" } }) },
      "Parameters" => { "Pass" => { "Type" => "String", "NoEcho" => true } })
    client = deployed(body: body, parameters: { "Pass" => "****" })
    out = D::Fakes::Output.new

    result = deploy(client, out, body: body, options: unattended)

    assert_equal :no_changes, result.outcome, "the masked value compares equal to itself"
    assert_equal SKIPPED, client.operations
    assert_empty client.calls_to(:create_change_set)
  end

  def test_a_no_echo_parameter_keeps_its_deployed_value_when_nothing_is_given
    body = template(resources: { "Bucket" => BUCKET.merge("Properties" => { "BucketName" => { "Ref" => "Pass" } }) },
      "Parameters" => { "Pass" => { "Type" => "String", "NoEcho" => true } })
    client = deployed(body: body, parameters: { "Pass" => "****" })

    result = deploy(client, body: body, options: unattended)

    assert_equal :no_changes, result.outcome,
      "the parameter is not given again, and its deployed value is kept (UsePreviousValue)"
    refute_includes client.operations, :create_change_set
  end

  def test_a_no_echo_parameter_given_again_is_sent_as_given
    body = template(resources: { "Bucket" => BUCKET.merge("Properties" => { "BucketName" => { "Ref" => "Pass" } }) },
      "Parameters" => { "Pass" => { "Type" => "String", "NoEcho" => true } })
    client = deployed(body: body, parameters: { "Pass" => "****" })

    result = deploy(client, body: body, options: unattended(parameters: { "Pass" => "new-secret" }))

    assert_equal :deployed, result.outcome
    assert_equal [ { parameter_key: "Pass", parameter_value: "new-secret" } ],
      client.kwargs_of(:create_change_set).first[:parameters]
  end

  # --- --previous-parameters: the CDK's two routes (deploy-stack.ts:299-301 at
  # f7c9dca95f440a076c2abd61b66b984624b8548e, in aws/aws-cdk-cli)

  # With --previous-parameters, on by default, the stack's value comes before
  # the template's default (cfn-api.ts:628-637): a parameter deployed with
  # another value than its default is sent back as use_previous_value, and a
  # deploy with nothing new is skipped.
  def test_a_defaulted_parameter_keeps_the_value_the_stack_has_by_default
    body = template(resources: { "Bucket" => BUCKET }, "Parameters" => { "Size" => { "Type" => "Number", "Default" => 5 } })
    client = deployed(body: body, parameters: { "Size" => "9" })

    result = deploy(client, body: body, options: unattended)

    assert_equal :no_changes, result.outcome, "the stack keeps the 9 it has"
    assert_empty client.calls_to(:create_change_set)
  end

  # --no-previous-parameters is the CDK's supplyAll: the stack's values are not
  # offered, a defaulted parameter falls to its default and is not sent, and
  # the skip rule then sees a difference and creates the change set.
  def test_without_previous_parameters_a_defaulted_parameter_falls_to_its_default_and_nothing_is_sent
    body = template(resources: { "Bucket" => BUCKET },
      "Parameters" => { "Size" => { "Type" => "Number", "Default" => 5 }, "Env" => { "Type" => "String" } })
    client = deployed(body: body, parameters: { "Size" => "9", "Env" => "prod" })

    result = deploy(client, body: body, options: unattended(parameters: { "Env" => "prod" }, use_previous_parameters: false))

    assert_equal :deployed, result.outcome, "the default differs from what the stack has, so the change set decides"
    assert_equal [ { parameter_key: "Env", parameter_value: "prod" } ], client.kwargs_of(:create_change_set).first[:parameters],
      "the given value, and no previous one"
  end

  def test_without_previous_parameters_a_parameter_with_no_value_and_no_default_is_refused_before_any_request
    body = template(resources: { "Bucket" => BUCKET.merge("Properties" => { "BucketName" => { "Ref" => "Pass" } }) },
      "Parameters" => { "Pass" => { "Type" => "String", "NoEcho" => true } })
    client = deployed(body: body, parameters: { "Pass" => "****" })

    error = assert_raises(D::ParametersMissing) do
      deploy(client, body: body, options: unattended(use_previous_parameters: false))
    end

    assert_match(/missing a value: Pass/, error.message)
    assert_equal 1, RubyCdk::Deploy.exit_code_for(error)
    assert_empty client.calls_to(:create_change_set)
  end

  def test_with_previous_parameters_given_a_no_echo_parameter_is_still_kept
    body = template(resources: { "Bucket" => BUCKET.merge("Properties" => { "BucketName" => { "Ref" => "Pass" } }) },
      "Parameters" => { "Pass" => { "Type" => "String", "NoEcho" => true } })
    client = deployed(body: body, parameters: { "Pass" => "****" })

    result = deploy(client, body: body, options: unattended(use_previous_parameters: true))

    assert_equal :no_changes, result.outcome, "the flag given is the default"
    assert_empty client.calls_to(:create_change_set)
  end

  def test_a_skipped_deploy_still_reconciles_termination_protection
    client = deployed

    result = deploy(client, stack: Stack.new(termination_protection: true), options: unattended)

    assert_equal :no_changes, result.outcome
    assert_equal [ { enabled: true } ], client.calls_to(:update_termination_protection).map(&:kwargs)
  end

  def test_a_skipped_deploy_writes_the_outputs_file
    client = deployed
    path = File.join(Dir.tmpdir, "ruby-cdk-skip-#{object_id}.json")

    deploy(client, options: unattended(outputs_file: path))
    written = File.read(path)
    FileUtils.rm_f(path)

    assert_equal "#{JSON.pretty_generate("blog" => OUTPUTS)}\n", written, "the file holds { stack name => outputs }"
  end
end
