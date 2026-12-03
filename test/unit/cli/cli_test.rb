# frozen_string_literal: true

require "test_helper"
require "support/cli_helpers"

# The edge of the command line: the version, the exit, and what a usage error
# looks like.
class CliTest < CliHelpers::TestCase
  def test_version_prints_the_gem_version
    result = cli("version")

    assert_equal 0, result.code
    assert_equal "#{RubyCdk::VERSION}\n", result.out.string
    assert_equal "", result.err.string
  end

  def test_version_flag_prints_the_gem_version
    result = cli("--version")

    assert_equal 0, result.code
    assert_equal "#{RubyCdk::VERSION}\n", result.out.string
  end

  def test_the_short_v_is_verbose_as_in_the_cdk_and_not_the_version
    alone = cli("-v")
    with_a_command = cli("version", "-v")

    assert_equal 1, alone.code, "only an option was given, so no command was"
    assert_match(/ruby-cdk commands:/, alone.out.string)
    assert_equal 0, with_a_command.code
  end

  def test_run_answers_a_code_and_does_not_exit
    io = RubyCdk::Cli::Io.new(out: StringIO.new, err: StringIO.new, stdin: StringIO.new)

    assert_equal 0, RubyCdk::CLI.run([ "version" ], io:)
    assert_equal 1, RubyCdk::CLI.run([ "bogus" ], io:)
  end

  def test_main_exits_with_the_command_s_code
    succeeded = assert_raises(SystemExit) { capture_io { RubyCdk::CLI.main([ "version" ]) } }
    failed = assert_raises(SystemExit) { capture_io { RubyCdk::CLI.main([ "bogus" ]) } }

    assert_equal 0, succeeded.status
    assert_equal 1, failed.status
  end

  # --- usage errors: exit 1, and the command to run next

  def test_no_command_prints_the_help_and_is_a_usage_error
    result = cli

    assert_equal 1, result.code, "as the CDK's demandCommand(1): a bare invocation is not a command"
    assert_match(/^ruby-cdk commands:/, result.out.string)
    assert_match(/ruby-cdk deploy \[STACK\.\.\.\]/, result.out.string)
    assert_equal "Run `ruby-cdk help COMMAND` to read about a command, for example `ruby-cdk help deploy`.\n", result.err.string
  end

  def test_only_options_and_no_command_is_the_help_and_a_usage_error
    result = cli("--verbose", "--quiet")

    assert_equal 1, result.code
    assert_match(/^ruby-cdk commands:/, result.out.string)
    assert_match(/Run `ruby-cdk help COMMAND`/, result.err.string)
  end

  def test_help_is_not_an_error
    [ [ "--help" ], [ "help" ], [ "-h" ], [ "help", "deploy" ], [ "help", "ls" ] ].each do |words|
      result = cli(*words)

      assert_equal 0, result.code, words.join(" ")
      assert_match(/^Usage:|^ruby-cdk commands:/, result.out.string)
    end
  end

  def test_the_help_of_one_command_shows_its_own_options_and_the_global_ones
    deploy = cli("help", "deploy")

    assert_equal 0, deploy.code
    assert_match(/--outputs-file/, deploy.out.string)
    assert_match(/--no-execute/, deploy.out.string)
    assert_match(/--on-failure/, deploy.out.string)
    assert_match(/--parameters/, deploy.out.string)
    assert_match(/--tags/, deploy.out.string)
    assert_match(/--all/, deploy.out.string)
    assert_match(/\[--app=APP\]/, deploy.out.string)
    assert_match(/\[--out=OUT\]/, deploy.out.string)
    assert_match(/--profile/, deploy.out.string)
    assert_match(/--region/, deploy.out.string)
    assert_match(/--account/, deploy.out.string)

    synth = cli("help", "synth")
    refute_match(/--outputs-file|--no-execute|--on-failure|--parameters/, synth.out.string)

    destroy = cli("help", "destroy")
    assert_match(/--all/, destroy.out.string)
    refute_match(/--outputs-file|--no-execute|--parameters/, destroy.out.string)
  end

  def test_an_unknown_command_is_a_usage_error_naming_the_help
    result = cli("bogus")

    assert_equal 1, result.code
    assert_equal "", result.out.string
    assert_includes result.err.string, "ruby-cdk: Could not find command \"bogus\".\n"
    assert_includes result.err.string, "Run `ruby-cdk help` to see what the commands are.\n"
  end

  def test_an_unknown_option_is_a_usage_error_naming_the_command_s_help
    result = cli("version", "--bogus")

    assert_equal 1, result.code
    assert_equal "", result.out.string
    assert_includes result.err.string, "Unknown switches \"--bogus\""
    assert_includes result.err.string, "Run `ruby-cdk help version` to see what it takes.\n"
  end

  def test_the_option_of_another_command_is_unknown
    result = cli("synth", "--no-execute")

    assert_equal 1, result.code
    assert_includes result.err.string, "Unknown switches \"--no-execute\""
    assert_includes result.err.string, "Run `ruby-cdk help synth` to see what it takes.\n"
  end

  def test_an_option_may_come_before_the_command_as_the_cdk_writes_it
    write_app(ONE_STACK)

    result = cli("--app", "cdk.rb", "--quiet", "ls")

    assert_equal 0, result.code
    assert_equal "hello\n", result.out.string
  end

  # --- -c/--context: the command line's context reaches the app

  CONTEXT_APP = <<~RUBY
    require "ruby-cdk"
    RubyCdk::App.new(context: { "imageTag" => "base", "snapshotId" => "base-s", "fromApp" => "yes" }) do |app|
      RubyCdk::Stack.new(app, "hello") do
        output("ImageTag", value: app.try_get_context("imageTag"))
        output("SnapshotId", value: app.try_get_context(:snapshotId))
        output("FromApp", value: app.try_get_context("fromApp"))
        output("Missing", value: app.try_get_context("missing").inspect)
      end
    end
  RUBY

  def outputs_of_hello
    JSON.parse(File.binread(File.join(dir, "cdk.out", "hello.template.json"))).fetch("Outputs")
  end

  def test_context_before_the_command_reaches_the_app_and_overrides_its_base
    write_app(CONTEXT_APP)

    result = cli("-c", "imageTag=abc", "synth", "--quiet")

    assert_equal 0, result.code
    assert_equal({ "ImageTag" => { "Value" => "abc" }, "SnapshotId" => { "Value" => "base-s" },
      "FromApp" => { "Value" => "yes" }, "Missing" => { "Value" => "nil" } }, outputs_of_hello)
  end

  def test_a_repeatable_context_after_the_command_and_values_with_equals_signs
    write_app(CONTEXT_APP)

    result = cli("synth", "-c", "imageTag=abc=def", "-c", "snapshotId=s1", "--quiet")

    assert_equal 0, result.code
    outputs = outputs_of_hello
    assert_equal "abc=def", outputs.fetch("ImageTag").fetch("Value")
    assert_equal "s1", outputs.fetch("SnapshotId").fetch("Value")
  end

  def test_the_long_context_option_works_before_and_after_the_command
    write_app(CONTEXT_APP)

    before = cli("--context", "imageTag=before", "synth", "--quiet")
    assert_equal 0, before.code
    assert_equal "before", outputs_of_hello.fetch("ImageTag").fetch("Value")

    after = cli("synth", "--context", "imageTag=after", "--quiet")
    assert_equal 0, after.code
    assert_equal "after", outputs_of_hello.fetch("ImageTag").fetch("Value")
  end

  def test_a_context_word_without_an_equals_sign_is_a_usage_error
    write_app(CONTEXT_APP)

    result = cli("synth", "-c", "imageTag")

    assert_equal 1, result.code
    assert_includes result.err.string, "ruby-cdk: -c/--context takes KEY=VALUE, and \"imageTag\" is not one\n"
    assert_includes result.err.string, "Run `ruby-cdk synth` again with -c KEY=VALUE.\n"
  end

  def test_a_context_with_a_blank_key_is_a_usage_error
    write_app(CONTEXT_APP)

    result = cli("synth", "-c", "=abc")

    assert_equal 1, result.code
    assert_includes result.err.string, "ruby-cdk: -c/--context needs a key before the first =, and \"=abc\" has none\n"
    assert_includes result.err.string, "Run `ruby-cdk synth` again with -c KEY=VALUE.\n"
  end

  def test_a_context_key_given_twice_is_a_usage_error
    write_app(CONTEXT_APP)

    result = cli("synth", "-c", "imageTag=abc", "-c", "imageTag=def")

    assert_equal 1, result.code
    assert_includes result.err.string, "ruby-cdk: -c/--context names \"imageTag\" twice: \"abc\" and \"def\"\n"
    assert_includes result.err.string, "Run `ruby-cdk synth` again with imageTag=VALUE once.\n"
  end

  def test_the_help_of_a_command_that_does_not_exist_points_at_the_list
    result = cli("help", "bogus")

    assert_equal 1, result.code
    assert_includes result.err.string, "Could not find command \"bogus\""
    assert_includes result.err.string, "Run `ruby-cdk help` to see what the commands are.\n"
  end

  # --- colour, as the CDK decides it (cli.ts:74-83): --no-color, then --color, then a terminal

  def test_colour_only_when_allowed_and_standard_out_is_a_terminal
    write_app(ONE_STACK)

    refute_includes cli("synth", "nope").err.string, "\e[", "no terminal, no colour"
    assert_includes cli("synth", "nope", terminal: true).err.string, "\e[31m", "a terminal has colour"
    refute_includes cli("synth", "nope", "--no-color", terminal: true).err.string, "\e[", "--no-color wins over a terminal"
    assert_includes cli("synth", "nope", "--color").err.string, "\e[31m", "--color forces it without a terminal"
    refute_includes cli("synth", "nope", "--color", "--no-color", terminal: true).err.string, "\e[", "--no-color wins over --color"
  end

  def test_nothing_the_command_line_prints_through_thor_carries_colour
    refute_includes cli("bogus", "--color", terminal: true).err.string, "\e["
    refute_includes cli("--help", "--color", terminal: true).out.string, "\e["
  end

  # --- a failure the command line does not know

  def test_a_failure_nobody_expected_is_reported_as_a_bug_without_the_gem_s_backtrace
    write_app(ONE_STACK)

    plain = cli("deploy", *unattended)
    verbose = cli("deploy", "--verbose", *unattended)

    assert_equal 1, plain.code
    assert_includes plain.err.string, "ruby-cdk: CliHelpers::NoAws::Asked: the command asked the adapters for a region"
    assert_includes plain.err.string, "Report it as a bug in ruby-cdk, with the command and this output.\n"
    refute_match(/lib\/ruby_cdk\//, plain.err.string)

    assert_equal 1, verbose.code
    assert_match(/lib\/ruby_cdk\/cli\/session\.rb:\d+:in/, verbose.err.string)
  end

  def test_main_exits_with_130_on_interrupt
    original = RubyCdk::CLI.method(:run)
    RubyCdk::CLI.define_singleton_method(:run) { |*| raise Interrupt }
    interrupted = assert_raises(SystemExit) { RubyCdk::CLI.main([ "version" ]) }

    assert_equal RubyCdk::CLI::INTERRUPTED, interrupted.status
  ensure
    RubyCdk::CLI.define_singleton_method(:run, original)
  end

  def test_shell_routes_stderr_to_io_err
    io = RubyCdk::Cli::Io.new(out: StringIO.new, err: StringIO.new, stdin: StringIO.new)
    shell = RubyCdk::Cli::Shell.new(io, CliHelpers::NoAws.new)

    assert_same io.err, shell.stderr
  end

  def test_cli_aws_seam_delegates_to_sdk_adapters_without_network
    require "aws-sdk-core"
    previous = Aws.config.dup
    Aws.config[:stub_responses] = true

    assert_equal "eu-west-1", RubyCdk::Cli::Aws.region(profile: nil, region: "eu-west-1")

    clients = RubyCdk::Cli::Aws.clients(profile: nil, region: "eu-west-1")
    assert_instance_of RubyCdk::Deploy::Sdk::CloudFormationClient, clients.cfn
    assert_instance_of RubyCdk::Deploy::Sdk::ObjectStoreClient, clients.store

    ec2 = RubyCdk::Cli::Aws.ec2_client(profile: nil, region: "eu-west-1")
    assert_instance_of RubyCdk::Deploy::Sdk::Ec2Client, ec2

    ssm = RubyCdk::Cli::Aws.ssm_client(profile: nil, region: "eu-west-1")
    assert_instance_of RubyCdk::Deploy::Sdk::SsmClient, ssm
  ensure
    Aws.config.replace(previous) if previous
  end
end
