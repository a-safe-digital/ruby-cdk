# frozen_string_literal: true

require "json"
require "test_helper"
require "support/cli_helpers"

# `ruby-cdk lookup`, in process: the miss is answered against a fake EC2
# client, the cache beside the app file is written, and the synthesis that
# follows reads it. No client is ever built; the one object that builds them
# is replaced, as in every other command-line test. This is the tool's own
# feature (decision D-022), so these tests have no CDK origin.
class CliLookupTest < CliHelpers::TestCase
  ACCOUNT = CliHelpers::ACCOUNT
  REGION = CliHelpers::REGION

  # The EC2 client the lookup command reads through, as the fake the test
  # chose. It answers one VPC per id and keeps what it was asked.
  class FakeEc2
    attr_reader :calls

    def initialize(account: ACCOUNT, answers: {})
      @account = account
      @answers = answers
      @calls = []
    end

    def account
      @account
    end

    def lookup_vpc(vpc_id:, tags: {})
      @calls << { vpc_id: vpc_id, tags: tags }
      raise ArgumentError, "nothing stubbed for #{vpc_id.inspect}" unless @answers.key?(vpc_id)

      @answers[vpc_id]
    end
  end

  # The SSM client of the same seam, answering one parameter per name.
  class FakeSsm
    attr_reader :calls

    def initialize(account: ACCOUNT, answers: {})
      @account = account
      @answers = answers
      @calls = []
    end

    def account
      @account
    end

    def lookup_parameter(name:)
      @calls << { name: name }
      raise ArgumentError, "nothing stubbed for #{name.inspect}" unless @answers.key?(name)

      @answers[name]
    end
  end

  # The client seam with an EC2 client, refusing everything else: the lookup
  # command touches no CloudFormation client and resolves no region itself.
  # A test hands it the SSM client too when the app asks for one.
  class LookupAws
    attr_reader :ec2, :ssm, :client_calls, :ssm_calls

    def initialize(ec2, ssm: nil)
      @ec2 = ec2
      @ssm = ssm
      @client_calls = []
      @ssm_calls = []
    end

    def ec2_client(profile:, region:)
      @client_calls << [ profile, region ]
      @ec2
    end

    def ssm_client(profile:, region:)
      raise ArgumentError, "no SSM client was stubbed" unless @ssm

      @ssm_calls << [ profile, region ]
      @ssm
    end
  end

  def answer_for(vpc_id, region: REGION)
    {
      "vpc_id" => vpc_id,
      "cidr" => "10.0.0.0/16",
      "owner_account_id" => ACCOUNT,
      "region" => region,
      "availability_zones" => %w[eu-west-1a eu-west-1b],
      "subnet_groups" => [
        { "name" => "Public", "type" => "public", "subnets" => [
          { "availability_zone" => "eu-west-1a", "subnet_id" => "subnet-1", "route_table_id" => "rtb-1", "cidr" => "10.0.0.0/19" },
          { "availability_zone" => "eu-west-1b", "subnet_id" => "subnet-2", "route_table_id" => "rtb-2", "cidr" => "10.0.0.32/19" }
        ] }
      ]
    }
  end

  def key_for(vpc_id, region: REGION)
    "vpc:account=#{ACCOUNT}:region=#{region}:vpc-id=#{vpc_id}"
  end

  # The answer the SSM adapter shapes for one parameter, as the contract has it.
  def parameter_answer_for(name, type: "String")
    {
      "name" => name,
      "value" => "hunter2",
      "type" => type,
      "owner_account_id" => ACCOUNT,
      "region" => REGION
    }
  end

  def parameter_key_for(name, region: REGION)
    "ssm:account=#{ACCOUNT}:name=#{name}:region=#{region}"
  end

  # An app of one stack per parameter name, each consuming the looked-up value.
  def write_parameter_app(names)
    stacks = names.each_with_index.map do |name, index|
      <<~RUBY
        RubyCdk::Stack.new(app, "app#{index}", env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do
          parameter = RubyCdk::SSM::Parameter.from_lookup(self, "Pwd", name: "#{name}")
          resource("Use", "AWS::SNS::Topic", properties: { "TopicName" => parameter.value })
        end
      RUBY
    end
    write_app(<<~RUBY)
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        #{stacks.join}
      end
    RUBY
  end

  # An app of one stack per VPC id, each consuming the looked-up id.
  def write_lookup_app(ids)
    stacks = ids.each_with_index.map do |id, index|
      <<~RUBY
        RubyCdk::Stack.new(app, "net#{index}", env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do
          vpc = RubyCdk::EC2::Vpc.from_lookup(self, "Net", vpc_id: "#{id}")
          resource("Use", "AWS::SNS::Topic", properties: { "TopicName" => vpc.vpc_id })
        end
      RUBY
    end
    write_app(<<~RUBY)
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        #{stacks.join}
      end
    RUBY
  end

  # The path as the command names it: the working directory it runs from is
  # the real path, which on macOS spells /private/var where mktmpdir says /var.
  def cache_file
    File.join(File.realpath(dir), "cdk.context.json")
  end

  # --- the flow: miss, answer, cache, hit

  def test_a_lookup_answers_the_miss_writes_the_cache_and_synthesizes
    write_lookup_app([ "vpc-111" ])
    aws = LookupAws.new(FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111") }))

    result = cli("lookup", aws: aws)

    assert_equal 0, result.code
    entries = JSON.parse(File.read(cache_file))
    assert_equal answer_for("vpc-111"), entries.fetch(key_for("vpc-111"))
    assert_equal [ "vpc-111" ], aws.ec2.calls.map { |call| call[:vpc_id] }
    template = JSON.parse(File.read(File.join(dir, "cdk.out", "net0.template.json")))
    assert_equal "vpc-111", template.fetch("Resources").fetch("Use").fetch("Properties").fetch("TopicName")
    assert_includes result.err.string, "Answered #{key_for("vpc-111")}"
    assert_includes result.err.string, "Wrote 1 answer into #{cache_file}"
    assert_includes result.err.string, "Successfully synthesized to"
  end

  def test_misses_of_several_stacks_are_answered_in_one_run
    write_lookup_app([ "vpc-111", "vpc-222" ])
    aws = LookupAws.new(FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111"), "vpc-222" => answer_for("vpc-222") }))

    result = cli("lookup", aws: aws)

    assert_equal 0, result.code
    entries = JSON.parse(File.read(cache_file))
    assert_equal [ key_for("vpc-111"), key_for("vpc-222") ], entries.keys.sort
    assert_equal 2, aws.ec2.calls.length, "each query went to the adapter once"
    assert_includes result.err.string, "Wrote 2 answers into #{cache_file}"
  end

  def test_the_second_run_answers_nothing_again
    write_lookup_app([ "vpc-111" ])
    cli("lookup", aws: LookupAws.new(FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111") })))

    second = LookupAws.new(FakeEc2.new)
    result = cli("lookup", aws: second)

    assert_equal 0, result.code
    assert_empty second.ec2.calls, "the cache answers the query; the adapter is not asked"
    assert_includes result.err.string, "Nothing to look up"
    assert_includes result.err.string, "Successfully synthesized to"
  end

  def test_a_synth_after_a_lookup_prints_the_template_and_builds_no_client
    write_lookup_app([ "vpc-111" ])
    cli("lookup", aws: LookupAws.new(FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111") })))

    result = cli("synth")

    assert_equal 0, result.code
    assert_includes result.out.string, "\"TopicName\": \"vpc-111\""
  end

  # --- what is printed

  def test_json_prints_one_object_per_answer_and_nothing_else_on_standard_out
    write_lookup_app([ "vpc-111" ])
    aws = LookupAws.new(FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111") }))

    result = cli("lookup", "--json", aws: aws)

    assert_equal 0, result.code
    assert_equal 1, result.records.length
    record = result.records.first
    assert_equal key_for("vpc-111"), record.fetch("key")
    assert_equal "the Vpc \"Net\" of the stack \"net0\"", record.fetch("where")
    assert_equal answer_for("vpc-111"), record.fetch("answer")
    assert_equal "", result.err.string, "the records carry the whole answer; nothing else is said"
  end

  def test_quiet_prints_nothing_for_a_person
    write_lookup_app([ "vpc-111" ])
    aws = LookupAws.new(FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111") }))

    result = cli("lookup", "--quiet", aws: aws)

    assert_equal 0, result.code
    assert_equal "", result.err.string
    assert File.file?(cache_file), "the cache is written all the same"
  end

  # --- the environment the query runs against

  def test_credentials_of_another_account_are_refused_and_nothing_is_cached
    write_lookup_app([ "vpc-111" ])
    aws = LookupAws.new(FakeEc2.new(account: "999999999999", answers: { "vpc-111" => answer_for("vpc-111") }))

    result = cli("lookup", aws: aws)

    assert_equal 1, result.code
    assert_includes result.err.string, "The credentials are for account 999999999999"
    assert_includes result.err.string, "the query is for #{ACCOUNT}"
    refute File.exist?(cache_file), "nothing was cached"
    assert_empty aws.ec2.calls, "no VPC was described with the wrong credentials"
  end

  def test_a_region_that_disagrees_with_the_stack_env_is_refused
    write_lookup_app([ "vpc-111" ])
    aws = LookupAws.new(FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111") }))

    result = cli("lookup", "--region", "us-east-1", aws: aws)

    assert_equal 1, result.code
    assert_includes result.err.string, "--region us-east-1 was given, but the query is for #{REGION}"
    assert_empty aws.client_calls, "no client was built"
    refute File.exist?(cache_file)
  end

  def test_account_is_an_assertion_on_the_resolved_credentials
    write_lookup_app([ "vpc-111" ])
    aws = LookupAws.new(FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111") }))

    result = cli("lookup", "--account", "888888888888", aws: aws)

    assert_equal 1, result.code
    assert_includes result.err.string, "--account 888888888888 was given, but the credentials are for account #{ACCOUNT}"
    refute File.exist?(cache_file)
  end

  def test_the_profile_travels_to_the_client
    write_lookup_app([ "vpc-111" ])
    aws = LookupAws.new(FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111") }))

    cli("lookup", "--profile", "monitoring", aws: aws)

    assert_equal [ [ "monitoring", REGION ] ], aws.client_calls
  end

  # --- what the command refuses

  def test_stack_names_are_refused
    write_lookup_app([ "vpc-111" ])

    result = cli("lookup", "net0")

    assert_equal 1, result.code
    assert_includes result.err.string, "`ruby-cdk lookup` takes no stack names"
    assert_includes result.err.string, "Run `ruby-cdk lookup` without arguments."
  end

  def test_an_adapter_refusal_is_reported_and_writes_nothing
    write_lookup_app([ "vpc-111" ])
    ec2 = FakeEc2.new(answers: {})
    def ec2.lookup_vpc(vpc_id:, tags: {})
      raise RubyCdk::PreconditionError, "No VPC matches this query in eu-west-1: vpc-id #{vpc_id}. Nothing was cached."
    end

    result = cli("lookup", aws: LookupAws.new(ec2))

    assert_equal 1, result.code
    assert_includes result.err.string, "No VPC matches this query"
    refute File.exist?(cache_file)
  end

  def test_plain_synth_on_a_miss_names_the_command_and_stops
    write_lookup_app([ "vpc-111" ])

    result = cli("synth")

    assert_equal 1, result.code
    assert_includes result.err.string, "Run `ruby-cdk lookup`"
    assert_includes result.err.string, "Nothing was synthesized"
    refute File.exist?(File.join(dir, "cdk.out", "net0.template.json"))
  end

  # --- the parameter queries of the same command

  def test_a_parameter_query_is_answered_through_the_ssm_client_and_cached
    write_parameter_app([ "/app/db-password" ])
    ssm = FakeSsm.new(answers: { "/app/db-password" => parameter_answer_for("/app/db-password") })
    aws = LookupAws.new(FakeEc2.new, ssm: ssm)

    result = cli("lookup", aws: aws)

    assert_equal 0, result.code
    entries = JSON.parse(File.read(cache_file))
    assert_equal parameter_answer_for("/app/db-password"), entries.fetch(parameter_key_for("/app/db-password"))
    assert_equal [ "/app/db-password" ], ssm.calls.map { |call| call[:name] }
    assert_equal [ [ nil, REGION ] ], aws.ssm_calls
    assert_empty aws.client_calls, "the EC2 client is not asked for a parameter query"
    template = JSON.parse(File.read(File.join(dir, "cdk.out", "app0.template.json")))
    assert_equal "hunter2", template.fetch("Resources").fetch("Use").fetch("Properties").fetch("TopicName")
    assert_includes result.err.string, "Answered #{parameter_key_for("/app/db-password")}"
    assert_includes result.err.string, "Wrote 1 answer into #{cache_file}"
  end

  def test_the_parameter_report_line_names_the_parameter_and_not_the_value
    write_parameter_app([ "/app/db-password" ])
    ssm = FakeSsm.new(answers: { "/app/db-password" => parameter_answer_for("/app/db-password") })

    result = cli("lookup", aws: LookupAws.new(FakeEc2.new, ssm: ssm))

    assert_equal 0, result.code
    assert_includes result.err.string, "/app/db-password (String) in #{REGION}"
    assert_includes result.err.string, "its value is only in the cache file"
    refute_includes result.err.string, "hunter2", "the value is not echoed to the terminal"
  end

  def test_a_vpc_and_a_parameter_miss_are_answered_in_one_run
    write_app(<<~RUBY)
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "net", env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do
          vpc = RubyCdk::EC2::Vpc.from_lookup(self, "Net", vpc_id: "vpc-111")
          parameter = RubyCdk::SSM::Parameter.from_lookup(self, "Pwd", name: "/app/db-password")
          resource("Use", "AWS::SNS::Topic", properties: { "TopicName" => [ vpc.vpc_id, parameter.value ].join("-") })
        end
      end
    RUBY
    ec2 = FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111") })
    ssm = FakeSsm.new(answers: { "/app/db-password" => parameter_answer_for("/app/db-password") })

    result = cli("lookup", aws: LookupAws.new(ec2, ssm: ssm))

    assert_equal 0, result.code
    entries = JSON.parse(File.read(cache_file))
    assert_equal [ parameter_key_for("/app/db-password"), key_for("vpc-111") ], entries.keys.sort
    assert_equal 1, ec2.calls.length
    assert_equal 1, ssm.calls.length
    assert_includes result.err.string, "Wrote 2 answers into #{cache_file}"
  end

  def test_credentials_of_another_account_refuse_a_parameter_query_and_nothing_is_cached
    write_parameter_app([ "/app/db-password" ])
    ssm = FakeSsm.new(account: "999999999999", answers: { "/app/db-password" => parameter_answer_for("/app/db-password") })

    result = cli("lookup", aws: LookupAws.new(FakeEc2.new, ssm: ssm))

    assert_equal 1, result.code
    assert_includes result.err.string, "The credentials are for account 999999999999"
    assert_empty ssm.calls, "no parameter was read with the wrong credentials"
    refute File.exist?(cache_file), "nothing was cached"
  end

  def test_missing_app_file_is_a_usage_error
    result = cli("lookup", "--app", "missing.rb")

    assert_equal 1, result.code
    assert_includes result.err.string, "There is no app file at"
  end

  def test_vpc_lookup_forwards_tag_filters_to_ec2_client
    write_app(<<~RUBY)
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "net", env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do
          vpc = RubyCdk::EC2::Vpc.from_lookup(self, "Net", tags: { "Env" => "prod" })
          resource("Use", "AWS::SNS::Topic", properties: { "TopicName" => vpc.vpc_id })
        end
      end
    RUBY
    ec2 = FakeEc2.new(answers: { nil => answer_for("vpc-tagged") })
    aws = LookupAws.new(ec2)

    result = cli("lookup", aws: aws)

    assert_equal 0, result.code
    assert_equal [ { vpc_id: nil, tags: { "Env" => "prod" } } ], ec2.calls
  end

  def test_unknown_lookup_provider_is_refused_in_client_and_query_dispatch
    write_app(<<~RUBY)
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "net", env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do
          query = RubyCdk::Context::Query.new(provider: "route53", account: "#{ACCOUNT}", region: "#{REGION}", args: {})
          raise RubyCdk::Context::Miss.new(query: query, path: "#{cache_file}", where: "custom")
        end
      end
    RUBY
    aws = LookupAws.new(FakeEc2.new)

    result = cli("lookup", aws: aws)

    assert_equal 1, result.code
    assert_includes result.err.string, "No adapter answers a route53 lookup"

    unknown_query = RubyCdk::Context::Query.new(provider: "route53", account: ACCOUNT, region: REGION, args: {})
    error = assert_raises RubyCdk::PreconditionError do
      RubyCdk::Cli::Lookup.answer_query(FakeEc2.new, unknown_query)
    end
    assert_includes error.message, "No adapter answers a route53 lookup"
  end

  def test_a_query_that_keeps_missing_after_caching_raises_answered_twice
    write_app(<<~RUBY)
      require "ruby-cdk"
      RubyCdk::App.new do |app|
        RubyCdk::Stack.new(app, "net", env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do
          query = RubyCdk::Context::Query.new(provider: "vpc", account: "#{ACCOUNT}", region: "#{REGION}", args: { "vpc-id" => "vpc-111" })
          raise RubyCdk::Context::Miss.new(query: query, path: "#{cache_file}", where: "looping")
        end
      end
    RUBY
    aws = LookupAws.new(FakeEc2.new(answers: { "vpc-111" => answer_for("vpc-111") }))

    result = cli("lookup", aws: aws)

    assert_equal 1, result.code
    assert_includes result.err.string, "was answered into the cache and the app still misses it"
  end
end
