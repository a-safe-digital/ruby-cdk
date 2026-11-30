# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/deploy/ssm_adapter"

# The SSM client behind the parameter lookups of D-022, on stub_responses,
# with stub credentials and an explicit region (D-024), as the EC2 adapter is
# tested. Nothing here reaches AWS: every request is answered by a stub. The
# one call and the shape of the answer are what the cache holds, so they are
# pinned here; this is the tool's own feature, not a port of the CDK's, so
# the file has no CDK origin.
class SsmAdapterTest < Minitest::Test
  S = RubyCdk::Deploy::Sdk
  ACCOUNT = "111122223333"
  STUB = Aws::Credentials.new("stub", "stub")
  REGION = "eu-west-1"
  NAME = "/app/db"

  def ssm
    @ssm ||= S.ssm_client(region: REGION, credentials: STUB, stub_responses: true)
  end

  def stub_identity(account: ACCOUNT)
    ssm.sts.stub_responses(:get_caller_identity, { account: account, arn: "arn:aws:iam::#{account}:user/deployer", user_id: "AIDAEXAMPLE" })
  end

  def stub_parameter(name: NAME, value: "hunter2", type: "String")
    ssm.raw.stub_responses(:get_parameter, { parameter: { name: name, value: value, type: type } })
  end

  def sent(operation)
    ssm.raw.api_requests.reverse.find { |request| request[:operation_name] == operation }[:params]
  end

  # --- the account

  def test_the_account_is_asked_of_sts
    stub_identity

    assert_equal ACCOUNT, ssm.account
  end

  # --- one query, answered

  def test_the_answer_names_the_parameter_its_value_and_its_type
    stub_identity
    stub_parameter

    assert_equal(
      { "name" => NAME, "value" => "hunter2", "type" => "String", "owner_account_id" => ACCOUNT, "region" => REGION },
      ssm.lookup_parameter(name: NAME)
    )
  end

  def test_a_string_list_answer_keeps_the_type_aws_read
    stub_identity
    stub_parameter(name: "/app/hosts", value: "a.internal,b.internal", type: "StringList")

    answer = ssm.lookup_parameter(name: "/app/hosts")

    assert_equal "StringList", answer.fetch("type")
    assert_equal "a.internal,b.internal", answer.fetch("value")
  end

  # --- the call that goes over the wire

  def test_the_call_carries_the_name_and_nothing_else
    stub_identity
    stub_parameter

    ssm.lookup_parameter(name: NAME)

    assert_equal({ name: NAME }, sent(:get_parameter),
      "the CDK's provider sends the Name and no WithDecryption (toolkit-lib ssm-parameters.ts)")
  end

  # --- the refusals

  def test_a_parameter_that_is_not_there_is_refused_with_what_is_checkable
    stub_identity
    ssm.raw.stub_responses(:get_parameter, Aws::SSM::Errors::ParameterNotFound.new(nil, "not found"))

    error = assert_raises(RubyCdk::PreconditionError) { ssm.lookup_parameter(name: NAME) }

    assert_includes error.message, "The parameter #{NAME} does not exist in account #{ACCOUNT}, region #{REGION}"
    assert_includes error.message, "ParameterNotFound"
    assert_includes error.message, "The name is the whole query"
    assert_includes error.message, "--profile"
  end

  def test_a_secure_string_is_refused_as_a_value_that_varies_on_every_call
    stub_identity
    stub_parameter(type: "SecureString", value: "AQECAHjZciphertext")

    error = assert_raises(RubyCdk::PreconditionError) { ssm.lookup_parameter(name: NAME) }

    assert_includes error.message, "is a SecureString"
    assert_includes error.message, "KMS ciphertext that differs on every call"
    assert_includes error.message, "{{resolve:ssm-secure:#{NAME}}}"
  end

  def test_an_aws_failure_is_translated_by_the_shared_error_shaping
    stub_identity
    ssm.raw.stub_responses(:get_parameter, Aws::SSM::Errors::AccessDeniedException.new(nil, "not authorized"))

    error = assert_raises(S::RequestFailed) { ssm.lookup_parameter(name: NAME) }

    assert_equal "AccessDeniedException", error.code
  end
end
