# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/constructs"
require "ruby_cdk/test"
require "support/core_helpers"

# The looked-up parameter, SSM::Parameter.from_lookup (decision D-022, the
# second context provider). This is the tool's own surface - the CDK's
# valueFromLookup answers only the value string - so it has no CDK origin
# file and no parity header (docs/07-testing.md section 10): the cases here
# hold the cache hit, the miss that names `ruby-cdk lookup`, the environment
# keying, and the shape of what a consumer template gets.
class ConstructsSsmParameterLookupTest < CoreHelpers::TestCase
  ACCOUNT = CoreHelpers::TestCase::TEST_ENV.account
  REGION = CoreHelpers::TestCase::TEST_ENV.region

  NAME = "/app/db-password"
  ANSWER = {
    "name" => NAME,
    "value" => "hunter2",
    "type" => "String",
    "owner_account_id" => ACCOUNT,
    "region" => REGION
  }.freeze

  # The query for the answer above, as the cache holds it: the props of a
  # key are sorted (Core::Context.key), so the name lands between the account
  # and the region.
  QUERY_KEY = "ssm:account=#{ACCOUNT}:name=#{NAME}:region=#{REGION}"

  # An app file in the test's directory, with the cache beside it, so that
  # the App.build! window names the cache the way a command does.
  def build_with_cache(cache: { QUERY_KEY => ANSWER }, app_body: default_app_body)
    RubyCdk::Context.write(File.join(dir, "cdk.context.json"), cache)
    path = File.join(dir, "cdk.rb")
    File.write(path, app_body)
    app = RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    [ app, app.stacks.first ]
  end

  def default_app_body(lookup: "RubyCdk::SSM::Parameter.from_lookup(self, \"Pwd\", name: \"#{NAME}\")")
    <<~RUBY
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "net", env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do
          @pwd = #{lookup}
          resource("Use", "AWS::SNS::Topic", properties: { "TopicName" => @pwd.value })
        end
      end
    RUBY
  end

  def looked_up_from(cache: { QUERY_KEY => ANSWER }, app_body: default_app_body)
    _app, stack = build_with_cache(cache: cache, app_body: app_body)
    stack.children.find { |child| child.id == "Pwd" }
  end

  # --- the hit

  def test_a_hit_answers_the_literals_the_cache_holds
    parameter = looked_up_from

    assert_equal NAME, parameter.parameter_name
    assert_equal "hunter2", parameter.value
    assert_equal "String", parameter.type, "the type is the one the parameter carries, as AWS read it"
  end

  def test_a_string_list_answer_keeps_its_type
    answer = ANSWER.merge("value" => "a.internal,b.internal", "type" => "StringList")
    parameter = looked_up_from(cache: { QUERY_KEY => answer })

    assert_equal "StringList", parameter.type
    assert_equal "a.internal,b.internal", parameter.value
  end

  def test_the_arn_is_the_same_string_the_created_parameter_answers
    parameter = looked_up_from
    created = RubyCdk::SSM::Parameter.new(
      RubyCdk::Stack.new(build_app(env: RubyCdk::Env.new(account: ACCOUNT, region: REGION)), "net"),
      "Pwd", name: NAME, value: "x"
    )

    assert_equal created.arn["Fn::Sub"][0], parameter.arn["Fn::Sub"][0]
    assert_equal "app/db-password", parameter.arn["Fn::Sub"][1].fetch("ParameterName"),
      "the name is the literal of the cache, the environment stays CloudFormation's"
  end

  def test_a_hit_synthesizes_no_ssm_resource_and_the_consumer_writes_the_value
    app, stack = build_with_cache
    app.synth
    template = RubyCdk::Test.template(stack)

    template.resource_count_is("AWS::SSM::Parameter", 0)
    template.resource_count_is("AWS::SNS::Topic", 1)
    assert_equal "hunter2", template.get("Resources.Use.Properties.TopicName").as_string
    written = JSON.parse(File.read(File.join(app.out_dir, "net.template.json")))
    assert_equal [ "Use" ], written.fetch("Resources").keys
  end

  # --- the keying

  def test_a_query_of_another_region_misses_even_when_the_name_matches
    RubyCdk::Context.write(File.join(dir, "cdk.context.json"), { QUERY_KEY => ANSWER })
    path = File.join(dir, "cdk.rb")
    File.write(path, default_app_body
      .sub("region: \"#{REGION}\")", "region: \"us-east-1\")")
      .sub("region: \"#{REGION}\"", "region: \"us-east-1\""))

    error = assert_raises(RubyCdk::Context::Miss) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end

    assert_equal "us-east-1", error.query.region, "the eu-west-1 entry is not read for another region"
    assert_includes error.message, "us-east-1"
  end

  def test_an_entry_that_names_another_account_than_its_key_is_refused
    path = File.join(dir, "cdk.rb")
    File.write(path, default_app_body)
    RubyCdk::Context.write(File.join(dir, "cdk.context.json"),
      { QUERY_KEY => ANSWER.merge("owner_account_id" => "999999999999") })

    error = assert_raises(RubyCdk::PreconditionError) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end
    assert_includes error.message, "999999999999"
    assert_includes error.message, "edited by hand"
  end

  # --- the miss

  def test_a_miss_raises_the_error_that_names_the_command
    path = File.join(dir, "cdk.rb")
    File.write(path, default_app_body)

    error = assert_raises(RubyCdk::Context::Miss) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end

    assert_equal QUERY_KEY, error.key
    assert_equal File.join(dir, "cdk.context.json"), error.path
    assert_equal "the Parameter \"Pwd\" of the stack \"net\"", error.where
    assert_includes error.message, "Run `ruby-cdk lookup`"
    assert_includes error.message, "name=#{NAME}"
  end

  def test_a_miss_writes_nothing_and_the_app_file_loads_again_cleanly
    path = File.join(dir, "cdk.rb")
    File.write(path, default_app_body)
    assert_raises(RubyCdk::Context::Miss) { RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out")) }

    refute File.exist?(File.join(dir, "cdk.context.json")), "synthesis writes no cache"
    refute File.exist?(File.join(dir, "out", "net.template.json")), "and no template"
  end

  # --- the refusals of the query

  def test_an_unconcrete_name_is_refused
    build_with_cache
    app_body = default_app_body.sub("name: \"#{NAME}\"", "name: RubyCdk::Lazy.new { \"#{NAME}\" }")
    path = File.join(dir, "cdk.rb")
    File.write(path, app_body)

    error = assert_raises(RubyCdk::UsageError) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end
    assert_includes error.message, "all arguments to from_lookup must be concrete"
    assert_includes error.message, "name takes the parameter's name String"
  end

  def test_a_lookup_outside_a_stack_is_refused
    app_body = <<~RUBY
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "net", env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do
          @pwd = RubyCdk::SSM::Parameter.from_lookup(app, "Pwd", name: "#{NAME}")
        end
      end
    RUBY
    path = File.join(dir, "cdk.rb")
    File.write(path, app_body)

    error = assert_raises(RubyCdk::UsageError) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end
    assert_includes error.message, "Parameter.from_lookup is made in a Stack"
  end

  def test_a_stack_without_env_is_refused_in_the_cdk_s_words
    app_body = default_app_body.sub(
      "RubyCdk::Stack.new(app, \"net\", env: RubyCdk::Env.new(account: \"#{ACCOUNT}\", region: \"#{REGION}\"))",
      "RubyCdk::Stack.new(app, \"net\")"
    )
    path = File.join(dir, "cdk.rb")
    File.write(path, app_body)

    error = assert_raises(RubyCdk::UsageError) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end
    assert_includes error.message, "Cannot retrieve value from context provider ssm since account/region are not specified at the stack level"
    assert_includes error.message, "Configure \"env\" with an account and region"
  end

  def test_an_app_without_a_context_file_is_refused
    parameter = nil
    stack_class = Class.new(RubyCdk::Stack) do
      define_method(:build) do
        parameter = RubyCdk::SSM::Parameter.from_lookup(self, "Pwd", name: NAME)
      end
    end
    app = RubyCdk::App.new(out_dir: File.join(dir, "out"))
    stack = stack_class.new(app, "net", env: RubyCdk::Env.new(account: ACCOUNT, region: REGION)) { }

    error = assert_raises(RubyCdk::UsageError) { stack.build }
    assert_includes error.message, "the App has no context cache to read"
    assert_includes error.message, RubyCdk::Context::FILE_NAME
    assert_nil parameter
  end

  def test_an_entry_of_a_shape_this_tool_did_not_write_is_refused
    path = File.join(dir, "cdk.rb")
    File.write(path, default_app_body)
    RubyCdk::Context.write(File.join(dir, "cdk.context.json"),
      { QUERY_KEY => ANSWER.except("value") })

    error = assert_raises(RubyCdk::PreconditionError) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end
    assert_includes error.message, "an entry this tool did not write"
    assert_includes error.message, "ruby-cdk lookup"
  end

  # --- the resource side of the created Parameter is not here

  def test_the_logical_id_and_the_grants_are_refused
    parameter = looked_up_from

    error = assert_raises(RubyCdk::UsageError) { parameter.logical_id }
    assert_includes error.message, "synthesizes no resources"
    assert_includes error.message, "the parameter exists"
    %i[grant_read grant_write].each do |what|
      error = assert_raises(RubyCdk::UsageError) { parameter.public_send(what, nil) }
      assert_includes error.message, "synthesizes no resources"
    end
  end
end
