# frozen_string_literal: true

require "test_helper"
require "ruby_cdk/constructs"
require "ruby_cdk/test"
require "support/core_helpers"

# The looked-up VPC, EC2::Vpc.from_lookup (decision D-022). This is the
# tool's own feature, not a port of the CDK's, so it has no CDK origin file
# and no parity header (docs/07-testing.md section 10): the cases here hold
# the cache hit, the miss that names `ruby-cdk lookup`, the refusals of an
# unconcrete query, and the shape of what a consumer template gets.
class ConstructsVpcLookupTest < CoreHelpers::TestCase
  ACCOUNT = CoreHelpers::TestCase::TEST_ENV.account
  REGION = CoreHelpers::TestCase::TEST_ENV.region

  VPC_ID = "vpc-0abc1234"
  ANSWER = {
    "vpc_id" => VPC_ID,
    "cidr" => "10.0.0.0/16",
    "owner_account_id" => ACCOUNT,
    "region" => REGION,
    "availability_zones" => %w[eu-west-1a eu-west-1b],
    "subnet_groups" => [
      {
        "name" => "Public",
        "type" => "public",
        "subnets" => [
          { "availability_zone" => "eu-west-1a", "subnet_id" => "subnet-public1", "route_table_id" => "rtb-public1", "cidr" => "10.0.0.0/19" },
          { "availability_zone" => "eu-west-1b", "subnet_id" => "subnet-public2", "route_table_id" => "rtb-public2", "cidr" => "10.0.0.32/19" }
        ]
      },
      {
        "name" => "Private",
        "type" => "private",
        "subnets" => [
          { "availability_zone" => "eu-west-1a", "subnet_id" => "subnet-private1", "route_table_id" => "rtb-private1", "cidr" => "10.0.0.64/19" }
        ]
      },
      {
        "name" => "Isolated",
        "type" => "isolated",
        "subnets" => [
          { "availability_zone" => "eu-west-1b", "subnet_id" => "subnet-isolated1", "route_table_id" => "rtb-isolated1", "cidr" => "10.0.0.128/19" }
        ]
      }
    ]
  }.freeze

  # The query for the answer above, as the cache holds it.
  QUERY_KEY = "vpc:account=#{ACCOUNT}:region=#{REGION}:vpc-id=#{VPC_ID}"

  def setup
    super
  end

  # An app file in the test's directory, with the cache beside it, so that
  # the App.build! window names the cache the way a command does.
  def build_with_cache(cache: { QUERY_KEY => ANSWER }, app_body: default_app_body)
    RubyCdk::Context.write(File.join(dir, "cdk.context.json"), cache)
    path = File.join(dir, "cdk.rb")
    File.write(path, app_body)
    app = RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    [ app, app.stacks.first ]
  end

  def default_app_body(lookup: "RubyCdk::EC2::Vpc.from_lookup(self, \"Net\", vpc_id: \"#{VPC_ID}\")")
    <<~RUBY
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "net", env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do
          @vpc = #{lookup}
          resource("Use", "AWS::SNS::Topic", properties: { "TopicName" => @vpc.vpc_id })
        end
      end
    RUBY
  end

  def looked_up_from(cache: { QUERY_KEY => ANSWER }, **options)
    _app, stack = build_with_cache(cache: cache, **options)
    stack.children.find { |child| child.id == "Net" }
  end

  # --- the hit

  def test_a_hit_answers_the_literals_the_cache_holds
    vpc = looked_up_from

    assert_equal VPC_ID, vpc.vpc_id
    assert_equal "10.0.0.0/16", vpc.vpc_cidr_block
    assert_equal %w[eu-west-1a eu-west-1b], vpc.azs
    assert_equal %w[subnet-public1 subnet-public2], vpc.public_subnet_ids
    assert_equal %w[subnet-private1], vpc.private_subnet_ids
    assert_equal %w[subnet-isolated1], vpc.isolated_subnet_ids
    assert_nil vpc.internet_gateway_id, "the CDK's LookedUpVpc leaves the gateway unset"
    assert_nil vpc.dns_support_enabled
    assert_nil vpc.dns_hostnames_enabled
  end

  def test_the_arn_is_the_same_string_the_created_vpc_answers
    vpc = looked_up_from
    created = nil
    stack = RubyCdk::Stack.new(build_app(env: RubyCdk::Env.new(account: ACCOUNT, region: REGION)), "net") do
      created = RubyCdk::EC2::Vpc.new(self, "Net", availability_zones: %w[eu-west-1a])
    end

    assert_equal created.vpc_arn["Fn::Sub"][0], vpc.vpc_arn["Fn::Sub"][0]
    assert_equal VPC_ID, vpc.vpc_arn["Fn::Sub"][1].fetch("VpcId"),
      "the id is the literal of the cache, the environment stays CloudFormation's"
  end

  def test_a_hit_synthesizes_no_ec2_resource_and_the_consumer_writes_the_literals
    app, stack = build_with_cache
    app.synth
    template = RubyCdk::Test.template(stack)

    template.resource_count_is("AWS::EC2::VPC", 0)
    template.resource_count_is("AWS::EC2::Subnet", 0)
    template.resource_count_is("AWS::SNS::Topic", 1)
    assert_equal VPC_ID, template.get("Resources.Use.Properties.TopicName").as_string
    written = JSON.parse(File.read(File.join(app.out_dir, "net.template.json")))
    assert_equal [ "Use" ], written.fetch("Resources").keys
  end

  def test_the_attributes_that_belong_to_a_created_resource_are_refused
    vpc = looked_up_from

    %i[logical_id vpc_default_network_acl vpc_default_security_group].each do |what|
      error = assert_raises(RubyCdk::UsageError) { vpc.public_send(what) }
      assert_includes error.message, "synthesizes no resources"
      assert_includes error.message, "Use #{vpc.path}.vpc_id where a Ref was meant"
    end
  end

  def test_a_hit_is_stable_across_two_builds_of_the_same_app
    first = looked_up_from
    second = looked_up_from

    assert_equal [ first.vpc_id, first.public_subnet_ids, first.azs ],
      [ second.vpc_id, second.public_subnet_ids, second.azs ]
  end

  # --- the query

  def test_tags_travel_into_the_query_and_the_key
    tagged = looked_up_from(
      cache: { "vpc:account=#{ACCOUNT}:region=#{REGION}:tag.Name=main:vpc-id=#{VPC_ID}" => ANSWER },
      app_body: default_app_body(lookup: "RubyCdk::EC2::Vpc.from_lookup(self, \"Net\", vpc_id: \"#{VPC_ID}\", tags: { Name: \"main\" })")
    )

    assert_equal VPC_ID, tagged.vpc_id
  end

  def test_a_tags_only_query_reads_the_entry_tagged_alone
    tagged = looked_up_from(
      cache: { "vpc:account=#{ACCOUNT}:region=#{REGION}:tag.Name=main" => ANSWER },
      app_body: default_app_body(lookup: "RubyCdk::EC2::Vpc.from_lookup(self, \"Net\", tags: { \"Name\" => \"main\" })")
    )

    assert_equal VPC_ID, tagged.vpc_id
  end

  def test_a_query_of_another_region_misses_even_when_the_vpc_id_matches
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

  # --- the miss

  def test_a_miss_raises_the_error_that_names_the_command
    path = File.join(dir, "cdk.rb")
    File.write(path, default_app_body)

    error = assert_raises(RubyCdk::Context::Miss) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end

    assert_equal QUERY_KEY, error.key
    assert_equal File.join(dir, "cdk.context.json"), error.path
    assert_equal "the Vpc \"Net\" of the stack \"net\"", error.where
    assert_includes error.message, "Run `ruby-cdk lookup`"
    assert_includes error.message, "vpc-id=#{VPC_ID}"
  end

  def test_a_miss_writes_nothing_and_the_app_file_loads_again_cleanly
    path = File.join(dir, "cdk.rb")
    File.write(path, default_app_body)
    assert_raises(RubyCdk::Context::Miss) { RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out")) }

    refute File.exist?(File.join(dir, "cdk.context.json")), "synthesis writes no cache"
    refute File.exist?(File.join(dir, "out", "net.template.json")), "and no template"
  end

  # --- the refusals of the query

  def test_an_unconcrete_vpc_id_is_refused
    build_with_cache
    app_body = default_app_body.sub("vpc_id: \"#{VPC_ID}\"", "vpc_id: RubyCdk::Lazy.new { \"vpc-1\" }")
    path = File.join(dir, "cdk.rb")
    File.write(path, app_body)

    error = assert_raises(RubyCdk::UsageError) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end
    assert_includes error.message, "all arguments to from_lookup must be concrete"
    assert_includes error.message, "vpc_id takes a VPC id String"
  end

  def test_tags_of_the_wrong_shape_are_refused
    build_with_cache
    path = File.join(dir, "cdk.rb")
    File.write(path, default_app_body.sub("vpc_id: \"#{VPC_ID}\")", "vpc_id: \"#{VPC_ID}\", tags: { \"Name\" => 5 })"))

    error = assert_raises(RubyCdk::UsageError) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end
    assert_includes error.message, "each tag takes a String or Symbol name and value"
  end

  def test_a_lookup_outside_a_stack_is_refused
    app_body = <<~RUBY
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "net", env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do
          @vpc = RubyCdk::EC2::Vpc.from_lookup(app, "Net", vpc_id: "#{VPC_ID}")
        end
      end
    RUBY
    path = File.join(dir, "cdk.rb")
    File.write(path, app_body)

    error = assert_raises(RubyCdk::UsageError) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end
    assert_includes error.message, "Vpc.from_lookup is made in a Stack"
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
    assert_includes error.message, "Cannot retrieve value from context provider vpc since account/region are not specified at the stack level"
    assert_includes error.message, "Configure \"env\" with an account and region"
  end

  def test_an_app_without_a_context_file_is_refused
    vpc = nil
    stack_class = Class.new(RubyCdk::Stack) do
      define_method(:build) do
        vpc = RubyCdk::EC2::Vpc.from_lookup(self, "Net", vpc_id: VPC_ID)
      end
    end
    app = RubyCdk::App.new(out_dir: File.join(dir, "out"))
    stack = stack_class.new(app, "net", env: RubyCdk::Env.new(account: ACCOUNT, region: REGION)) { }

    error = assert_raises(RubyCdk::UsageError) { stack.build }
    assert_includes error.message, "the App has no context cache to read"
    assert_includes error.message, RubyCdk::Context::FILE_NAME
    assert_nil vpc
  end

  def test_an_entry_of_a_shape_this_tool_did_not_write_is_refused
    path = File.join(dir, "cdk.rb")
    File.write(path, default_app_body)
    RubyCdk::Context.write(File.join(dir, "cdk.context.json"),
      { QUERY_KEY => ANSWER.except("subnet_groups") })

    error = assert_raises(RubyCdk::PreconditionError) do
      RubyCdk::App.build!(app_file: path, out_dir: File.join(dir, "out"))
    end
    assert_includes error.message, "an entry this tool did not write"
    assert_includes error.message, "ruby-cdk lookup"
  end

  def test_an_entry_that_names_another_account_than_its_key_is_refused_at_the_construct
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

  def test_from_lookup_refuses_non_hash_tags
    error = assert_raises(RubyCdk::UsageError) do
      app = RubyCdk::App.new(out_dir: File.join(dir, "out"))
      RubyCdk::Stack.new(app, "net", env: CoreHelpers::TestCase::TEST_ENV) do
        RubyCdk::EC2::Vpc.from_lookup(self, "Net", tags: "not-a-hash")
      end
    end

    assert_includes error.message, "tags takes a Hash"
  end
end
