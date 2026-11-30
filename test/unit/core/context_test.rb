# frozen_string_literal: true

require "test_helper"
require "fileutils"

# The context cache beside the app file (decision D-022): the file, the keys
# of its entries, and the refusal when a query has no answer. No CDK origin:
# the lookup design is this tool's own, and so are its tests.
class ContextCacheTest < Minitest::Test
  ACCOUNT = "111122223333"
  REGION = "eu-west-1"
  OTHER_ACCOUNT = "999999999999"
  OTHER_REGION = "us-east-1"

  def setup
    @dir = Dir.mktmpdir("ruby-cdk-context")
    @cache = File.join(@dir, RubyCdk::Context::FILE_NAME)
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def query(account: ACCOUNT, region: REGION, **args)
    RubyCdk::Context::Query.new(provider: "vpc", account: account, region: region,
      args: { "vpc-id" => "vpc-0abc1234" }.merge(args))
  end

  def answer(owner: ACCOUNT, region: REGION)
    {
      "vpc_id" => "vpc-0abc1234",
      "cidr" => "10.0.0.0/16",
      "owner_account_id" => owner,
      "region" => region,
      "availability_zones" => %w[eu-west-1a eu-west-1b]
    }
  end

  # --- the keys

  def test_the_key_carries_the_provider_the_environment_and_the_args_sorted
    assert_equal "vpc:account=#{ACCOUNT}:region=#{REGION}:vpc-id=vpc-0abc1234", query.key
  end

  def test_the_same_query_always_answers_the_same_key
    assert_equal query.key, query.key
    tagged = RubyCdk::Context::Query.new(provider: "vpc", account: ACCOUNT, region: REGION,
      args: { "vpc-id" => "vpc-0abc1234", "tag.Name" => "main" })

    assert_equal query.key, tagged.key.sub(":tag.Name=main", ""),
      "the tag lands between the environment and the id, sorted with the other arguments"
  end

  def test_another_environment_is_another_key_so_a_wrong_environment_cannot_hit
    refute_equal query.key, query(region: OTHER_REGION)
    refute_equal query.key, query(account: OTHER_ACCOUNT)
  end

  def test_a_colon_in_a_name_or_value_is_quoted_so_the_key_splits_back
    tagged = query("tag.awscdk:subnet" => "private", "vpc-id" => "vpc:weird")
    key = RubyCdk::Context.key(tagged)

    assert_includes key, "tag.awscdk$:subnet=private"
    assert_includes key, "vpc-id=vpc$:weird"
    assert_equal tagged.args, { "vpc-id" => "vpc:weird", "tag.awscdk:subnet" => "private" }
  end

  # --- the round trip

  def test_an_entry_written_is_the_entry_read
    RubyCdk::Context.write(@cache, { query.key => answer })

    assert_equal answer, RubyCdk::Context.read(@cache).fetch(query.key)
  end

  def test_the_written_bytes_are_pretty_sorted_and_free_of_timestamps
    first = query.key
    second = query(region: OTHER_REGION).key
    RubyCdk::Context.write(@cache, { second => answer(region: OTHER_REGION), first => answer })
    bytes = File.read(@cache)

    assert_equal "{\n  \"vpc:account=#{ACCOUNT}:region=#{REGION}:vpc-id=vpc-0abc1234\": {\n", bytes.lines.first(2).join,
      "the keys are sorted, so the bytes do not depend on the order the queries were answered in"
    assert_equal "#{JSON.pretty_generate(RubyCdk::Context.read(@cache).sort.to_h)}\n", bytes
    refute_match(/date|time|updated/i, bytes, "nothing in the file varies between machines")
  end

  def test_writing_twice_keeps_both_entries_and_the_file_sorted
    RubyCdk::Context.write(@cache, { query.key => answer })
    entries = RubyCdk::Context.read(@cache)
      .merge(query(region: OTHER_REGION).key => answer(region: OTHER_REGION))
    RubyCdk::Context.write(@cache, entries)

    read = RubyCdk::Context.read(@cache)
    assert_equal answer, read.fetch(query.key)
    assert_equal answer(region: OTHER_REGION), read.fetch(query(region: OTHER_REGION).key)
  end

  def test_reading_a_file_that_is_not_there_answers_nothing
    assert_empty RubyCdk::Context.read(@cache)
  end

  # --- the answer, and the refusals

  def test_an_answer_come_back_whole
    RubyCdk::Context.write(@cache, { query.key => answer })

    assert_equal answer, RubyCdk::Context.answer(@cache, query)
  end

  def test_a_query_without_an_entry_raises_the_miss_that_names_the_command
    error = assert_raises(RubyCdk::Context::Miss) do
      RubyCdk::Context.answer(@cache, query, where: "the Vpc \"Net\" of the stack \"blog\"")
    end

    assert_equal query, error.query
    assert_equal @cache, error.path
    assert_equal query.key, error.key
    message = error.message
    assert_includes message, "the Vpc \"Net\" of the stack \"blog\""
    assert_includes message, "vpc-id=vpc-0abc1234"
    assert_includes message, ACCOUNT
    assert_includes message, REGION
    assert_includes message, @cache
    assert_includes message, "Run `ruby-cdk lookup`"
  end

  def test_an_entry_that_names_another_environment_than_its_key_is_refused_not_read
    RubyCdk::Context.write(@cache, { query.key => answer(owner: OTHER_ACCOUNT) })

    error = assert_raises(RubyCdk::PreconditionError) { RubyCdk::Context.answer(@cache, query) }
    assert_includes error.message, OTHER_ACCOUNT
    assert_includes error.message, "edited by hand"
  end

  def test_an_entry_that_names_another_region_than_its_key_is_refused_not_read
    RubyCdk::Context.write(@cache, { query.key => answer(region: OTHER_REGION) })

    assert_raises(RubyCdk::PreconditionError) { RubyCdk::Context.answer(@cache, query) }
  end

  def test_a_file_that_is_not_json_is_refused_not_ignored
    File.write(@cache, "{ not json")

    error = assert_raises(RubyCdk::PreconditionError) { RubyCdk::Context.read(@cache) }
    assert_includes error.message, "not valid JSON"
    assert_includes error.message, "ruby-cdk lookup"
  end

  def test_a_file_whose_top_level_is_not_an_object_of_objects_is_refused
    File.write(@cache, JSON.generate([ "an array" ]))

    error = assert_raises(RubyCdk::PreconditionError) { RubyCdk::Context.read(@cache) }
    assert_includes error.message, "not a context cache this tool wrote"
  end

  def test_the_query_describes_itself_for_a_refusal
    tagged = RubyCdk::Context::Query.new(provider: "vpc", account: ACCOUNT, region: REGION,
      args: { "vpc-id" => "vpc-1", "tag.Name" => "main" })

    assert_equal "tag.Name=main, vpc-id=vpc-1", tagged.describe
  end

  def test_a_query_of_no_arguments_describes_as_nothing
    bare = RubyCdk::Context::Query.new(provider: "vpc", account: ACCOUNT, region: REGION, args: {})

    assert_empty bare.describe
  end
end
