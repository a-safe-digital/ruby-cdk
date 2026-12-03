# frozen_string_literal: true

require "test_helper"
require "support/cli_helpers"

# -c/--context, the command line's context for the app.
class CliContextOptionsTest < Minitest::Test
  def parse(*words)
    RubyCdk::Cli::ContextOptions.parse(words, command: "synth")
  end

  def test_no_option_is_no_context
    assert_equal({}, RubyCdk::Cli::ContextOptions.parse(nil, command: "synth"))
    assert_equal({}, RubyCdk::Cli::ContextOptions.parse([], command: "synth"))
  end

  def test_each_word_is_a_key_and_a_value
    assert_equal({ "imageTag" => "abc", "snapshotId" => "s1" }, parse("imageTag=abc", "snapshotId=s1"))
  end

  def test_the_value_keeps_every_equals_sign_after_the_first
    assert_equal({ "imageTag" => "abc=def=ghi" }, parse("imageTag=abc=def=ghi"))
  end

  def test_an_empty_value_is_still_a_value
    assert_equal({ "imageTag" => "" }, parse("imageTag="))
  end

  def test_a_word_without_an_equals_sign_is_a_usage_error
    error = assert_raises(RubyCdk::Cli::Usage) { parse("imageTag") }

    assert_equal '-c/--context takes KEY=VALUE, and "imageTag" is not one', error.message
    assert_equal "Run `ruby-cdk synth` again with -c KEY=VALUE.", error.next_step
  end

  def test_a_blank_key_is_a_usage_error
    [ "=abc", "   =abc" ].each do |word|
      error = assert_raises(RubyCdk::Cli::Usage) { parse(word) }

      assert_equal "-c/--context needs a key before the first =, and #{word.inspect} has none", error.message
      assert_equal "Run `ruby-cdk synth` again with -c KEY=VALUE.", error.next_step
    end
  end

  def test_a_key_given_twice_is_a_usage_error
    error = assert_raises(RubyCdk::Cli::Usage) { parse("imageTag=abc", "imageTag=def") }

    assert_equal '-c/--context names "imageTag" twice: "abc" and "def"', error.message
    assert_equal "Run `ruby-cdk synth` again with imageTag=VALUE once.", error.next_step
  end
end
