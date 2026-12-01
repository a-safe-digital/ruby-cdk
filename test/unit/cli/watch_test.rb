# frozen_string_literal: true

require "test_helper"
require "support/cli_helpers"

# `watch`, in process: the loop over the command line's own fake client, with
# the clock faked and the file changes scripted into the test's directory. No
# test waits, no client is built, nothing reaches AWS.
#
# The loop's seams are its own: Watch.run takes the sleep as a callable, which
# this suite answers with one that counts the polls and makes the scripted
# change at the poll the test names, and stop_after, the number of polls after
# the first deployment. The CDK's loop runs until its process is interrupted;
# a run through `CLI.run` that reached the loop would never end, so the
# end-to-end cases here are the ones that stop before it.
class CliWatchTest < CliHelpers::TestCase
  ACCOUNT = CliHelpers::ACCOUNT
  REGION = CliHelpers::REGION
  LATER = Time.at(2_000_000_000)
  LATER_STILL = Time.at(2_000_100_000)

  # One function, no assets. The env is pinned, so no --account is needed.
  FUNCTION_APP = <<~RUBY
    require "ruby-cdk"
    RubyCdk::App.new(env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do |app|
      RubyCdk::Stack.new(app, "fn") do
        resource("Func", "AWS::Lambda::Function", properties: {
          "Code" => { "S3Bucket" => "assets", "S3Key" => "new-key" },
          "FunctionName" => "my-function",
          "Handler" => "handler.run",
          "Runtime" => "ruby4.0",
          "Role" => "arn:aws:iam::#{ACCOUNT}:role/fn"
        })
      end
    end
  RUBY
  RUNTIME_CHANGED = FUNCTION_APP.sub('"ruby4.0"', '"ruby3.5"')
  ROLE_CHANGED = FUNCTION_APP.sub("role/fn", "role/other")

  # The same function with its code as a zipped directory, the way an app
  # carries it: the asset source directory is what the watch adds to the app
  # file, and a change under it is a change of the code.
  ASSET_APP = <<~RUBY
    require "ruby-cdk"
    RubyCdk::App.new(env: RubyCdk::Env.new(account: "#{ACCOUNT}", region: "#{REGION}")) do |app|
      RubyCdk::Stack.new(app, "fn") do
        code = asset.zip("lambda")
        resource("Func", "AWS::Lambda::Function", properties: {
          "Code" => code.s3_location,
          "FunctionName" => "my-function",
          "Handler" => "handler.run",
          "Runtime" => "ruby4.0",
          "Role" => "arn:aws:iam::#{ACCOUNT}:role/fn"
        })
      end
    end
  RUBY
  ASSET_APP_WITH_SECOND_ASSET = ASSET_APP.sub('code = asset.zip("lambda")',
    "code = asset.zip(\"lambda\")\n" +
    "        spare = asset.zip(\"extra\")\n" +
    "        resource(\"Spare\", \"AWS::Lambda::Function\", properties: {\n" +
    "          \"Code\" => spare.s3_location,\n" +
    "          \"FunctionName\" => \"my-spare\",\n" +
    "          \"Handler\" => \"handler.run\",\n" +
    "          \"Runtime\" => \"ruby4.0\",\n" +
    "          \"Role\" => \"arn:aws:iam::#{ACCOUNT}:role/fn\"\n" +
    "        })")

  def setup
    super
    # /var is a link to /private/var on this OS: the tool expands what it
    # prints, and the assertions here must expand the same way.
    @dir = File.realpath(@dir)
    FileUtils.mkdir_p(File.join(dir, "lambda"))
    change_file(File.join(dir, "lambda", "index.rb"), "def handler; end", LATER)
    change_file(File.join(dir, "lambda", ".hidden.rb"), "x = 1", LATER)
  end

  # --- the harness

  # A session as the command line builds it, with the watch command's options.
  def watch_session(aws, **given)
    verbose = given.delete(:verbose)
    io = RubyCdk::Cli::Io.new(out: StringIO.new, err: StringIO.new, stdin: StringIO.new)
    io.verbose = verbose == true
    options = RubyCdk::Cli::Session.options_from({ app: "cdk.rb", out: "cdk.out", interval: 1 }.merge(given))
    RubyCdk::Cli::Session.new(command: "watch", options:, io:, aws:)
  end

  # Runs the loop in the test's directory. on_sleep is called with the number
  # of the poll that is about to be taken; the scripted change happens there.
  # Answers [Result, the seconds every poll slept].
  def watch_run(aws, stop_after: 0, on_sleep: nil, **given)
    polls = []
    sleeper = lambda do |seconds|
      polls << seconds
      on_sleep&.call(polls.length)
    end
    session = watch_session(aws, **given)
    code = Dir.chdir(dir) { RubyCdk::Cli::Watch.run(session, [], sleep: sleeper, stop_after:) }
    [ Result.new(code:, out: session.io.out, err: session.io.err), polls ]
  end

  # Writes the app file, synthesizes it once, and registers the fake's stack
  # with the bytes: what is deployed before the watch starts. The app file on
  # disk still holds `body`, so a run over it as it stands has nothing to do,
  # and a test that wants a first deploy with a change rewrites the file.
  def given_deployed(body)
    write_app(body)
    Dir.chdir(dir) do
      RubyCdk::App.reset!
      RubyCdk::App.build!(app_file: "cdk.rb", out_dir: "cdk.out").synth
    end
    RubyCdk::App.reset!
    aws = CliHelpers::FakeAws.new
    aws.cfn.stack("fn", status: "UPDATE_COMPLETE",
      template: File.binread(File.join(dir, "cdk.out", "fn.template.json")))
    aws.store.bucket(RubyCdk::Assets.bucket_name(ACCOUNT, REGION)) if body.include?("asset.zip")
    aws
  end

  # A file change the next poll must see, whatever the clock does between the
  # snapshots: the content and an mtime of its own.
  def change_file(path, content, time)
    File.write(path, content)
    File.utime(time, time, path)
  end

  # --- what is watched

  def test_the_watchable_set_is_the_app_file_and_the_asset_source_directories
    aws = given_deployed(ASSET_APP)
    FileUtils.mkdir_p(File.join(dir, "extra"))

    result, polls = watch_run(aws)

    assert_equal 0, result.code
    assert_empty polls, "no poll is taken without stop_after asking for one"
    assert_includes result.err.string, "'watch' is observing the file '#{File.join(dir, "cdk.rb")}' for changes\n"
    assert_includes result.err.string, "'watch' is observing directory '#{File.join(dir, "lambda")}' for changes\n"
    refute_includes result.err.string, "'extra'", "a directory no manifest entry records is not watched"
  end

  def test_the_synthesis_directory_and_hidden_files_are_left_out
    aws = given_deployed(ASSET_APP)

    on_sleep = ->(poll) { change_file(File.join(dir, "lambda", ".hidden.rb"), "x = 2", LATER_STILL) if poll == 1 }
    result, polls = watch_run(aws, stop_after: 1, on_sleep:)

    assert_equal 0, result.code
    assert_equal [ 1.0 ], polls
    refute_includes result.err.string, "Detected change",
      "a hidden file is not watched, whatever it does to the asset hash"
    assert_empty aws.cfn.calls_to(:update_stack), "no watched change, no deploy"
  end

  # --- the first iteration

  def test_the_first_iteration_deploys_without_a_change_seen_and_without_a_poll
    aws = given_deployed(FUNCTION_APP)
    change_file(File.join(dir, "cdk.rb"), RUNTIME_CHANGED, LATER)

    result, polls = watch_run(aws)

    assert_equal 0, result.code
    assert_empty polls
    assert_equal 1, aws.cfn.calls_to(:update_stack).size
    assert_includes aws.cfn.last(:update_stack).kwargs[:template], '"ruby3.5"', "the template of this run, not the deployed one"
    assert_includes result.err.string, "Triggering initial 'ruby-cdk deploy'"
  end

  def test_the_first_iteration_hotswaps_by_default_and_warns_once
    aws = given_deployed(FUNCTION_APP)
    change_file(File.join(dir, "cdk.rb"), RUNTIME_CHANGED, LATER)

    result, = watch_run(aws)

    assert_equal 0, result.code
    assert_equal 1, aws.cfn.calls_to(:update_stack).size
    assert_empty aws.cfn.calls_to(:create_change_set), "no change set: the fast path is the default"
    assert_includes result.err.string, "✨ AWS::Lambda::Function 'my-function' hotswapped!"
    assert_equal 1, result.err.string.scan("deliberately introduce CloudFormation drift").size, "once per command"
    refute_includes result.err.string, "Approval for the hotswap", "the deploy never asks: the CDK's watch deploy never does"
  end

  # --- a change, and the deploy behind it

  def test_one_change_triggers_exactly_one_hotswap_deploy
    aws = given_deployed(FUNCTION_APP)
    app_path = File.join(dir, "cdk.rb")

    on_sleep = ->(poll) { change_file(app_path, RUNTIME_CHANGED, LATER) if poll == 1 }
    result, polls = watch_run(aws, stop_after: 2, on_sleep:)

    assert_equal 0, result.code
    assert_equal [ 1.0, 1.0 ], polls, "the interval is one second by default"
    assert_equal 1, aws.cfn.calls_to(:update_stack).size, "the first deploy skipped, the change deployed once"
    assert_empty aws.cfn.calls_to(:create_change_set)
    assert_includes result.err.string, "Detected change to '#{app_path}' (type: change). Triggering 'ruby-cdk deploy'"
    assert_equal 1, result.err.string.scan("Detected change to").size, "one deploy per change, and cdk.out does not re-trigger"
  end

  def test_a_file_appearing_in_an_asset_directory_is_an_add_and_hotswaps_the_code
    aws = given_deployed(ASSET_APP)
    old_key = JSON.parse(File.binread(File.join(dir, "cdk.out", "fn.template.json")))
      .dig("Resources", "Func", "Properties", "Code", "S3Key")

    on_sleep = lambda do |poll|
      change_file(File.join(dir, "lambda", "second.rb"), "def other; end", LATER_STILL) if poll == 1
    end
    result, = watch_run(aws, stop_after: 2, on_sleep:)

    assert_equal 0, result.code
    assert_includes result.err.string,
      "Detected change to '#{File.join(dir, "lambda", "second.rb")}' (type: add). Triggering 'ruby-cdk deploy'"
    assert_equal 1, aws.cfn.calls_to(:update_stack).size
    key = JSON.parse(aws.cfn.last(:update_stack).kwargs[:template]).dig("Resources", "Func", "Properties", "Code", "S3Key")
    refute_equal old_key, key, "the code carries the new asset hash"
  end

  def test_a_new_asset_directory_joins_the_watched_set_after_its_synthesis
    aws = given_deployed(ASSET_APP)
    app_path = File.join(dir, "cdk.rb")

    on_sleep = lambda do |poll|
      if poll == 1
        FileUtils.mkdir_p(File.join(dir, "extra"))
        change_file(File.join(dir, "extra", "keep.txt"), "x", LATER)
        change_file(app_path, ASSET_APP_WITH_SECOND_ASSET, LATER)
      else
        change_file(File.join(dir, "extra", "keep.txt"), "y", LATER_STILL)
      end
    end
    result, = watch_run(aws, stop_after: 2, on_sleep:, verbose: true)

    assert_equal 0, result.code
    assert_includes result.err.string, "'watch' now observes 1 new asset directory"
    assert_includes result.err.string,
      "Detected change to '#{File.join(dir, "extra", "keep.txt")}' (type: change). Triggering 'ruby-cdk deploy'"
  end

  # --- a change the fast path refuses is ignored, and the watch goes on

  def test_a_refused_change_is_reported_and_ignored_and_the_watch_continues
    aws = given_deployed(FUNCTION_APP)
    app_path = File.join(dir, "cdk.rb")

    on_sleep = ->(poll) { change_file(app_path, ROLE_CHANGED, LATER) if poll == 1 }
    result, polls = watch_run(aws, stop_after: 2, on_sleep:)

    assert_equal 0, result.code, "the watch does not end on a refused change"
    assert_equal [ 1.0, 1.0 ], polls, "the second poll happened after the refused deploy"
    assert_empty aws.cfn.calls_to(:update_stack), "the refused change applied nothing, and the first deploy was skipped"
    assert_empty aws.cfn.calls_to(:create_change_set)
    assert_includes result.err.string,
      "⚠️ The following non-hotswappable changes were found. To reconcile these using CloudFormation, " \
      "specify --hotswap-fallback"
    assert_includes result.err.string, "resource properties '[\"Role\"]' are not hotswappable on this resource type"
  end

  # --- a failing deploy is reported, and the loop watches on

  def test_a_deploy_that_raises_is_reported_and_the_loop_continues
    aws = given_deployed(FUNCTION_APP)
    change_file(File.join(dir, "cdk.rb"), RUNTIME_CHANGED, LATER)
    aws.cfn.on(:update_stack, RubyCdk::PreconditionError.new("the bucket is gone"))

    result, polls = watch_run(aws, stop_after: 1)

    assert_equal 0, result.code, "the loop reports and watches on"
    assert_includes result.err.string, "the bucket is gone"
    assert_equal [ 1.0 ], polls, "the poll happened after the failure"
  end

  def test_a_deploy_that_fails_in_the_engine_is_printed_and_the_loop_continues
    aws = given_deployed(FUNCTION_APP)
    change_file(File.join(dir, "cdk.rb"), RUNTIME_CHANGED, LATER)
    # The direct update of the fast path leaves the stack where the fake's
    # update_stack always leaves it, UPDATE_COMPLETE; this one ends rolled back.
    aws.cfn.on(:update_stack, lambda { |_call|
      aws.cfn.stack_record("fn").status = "UPDATE_ROLLBACK_COMPLETE"
      nil
    })

    result, = watch_run(aws, stop_after: 1)

    assert_equal 0, result.code
    assert_includes result.err.string, "Stack fn ended in UPDATE_ROLLBACK_COMPLETE"
  end

  def test_an_error_that_is_not_the_tool_s_is_reported_with_its_class
    aws = given_deployed(FUNCTION_APP)
    change_file(File.join(dir, "cdk.rb"), RUNTIME_CHANGED, LATER)
    aws.cfn.on(:stack_state, KeyError.new("odd"))

    result, = watch_run(aws, stop_after: 1)

    assert_equal 0, result.code
    assert_includes result.err.string, "KeyError: odd"
  end

  # --- the queued batch: a change during a deploy asks for one more

  def test_a_change_during_a_deploy_is_queued_for_one_more_deploy
    aws = given_deployed(FUNCTION_APP)
    change_file(File.join(dir, "cdk.rb"), RUNTIME_CHANGED, LATER)
    touched = false
    aws.cfn.on(:update_stack, lambda { |_call|
      unless touched
        touched = true
        change_file(File.join(dir, "cdk.rb"), RUNTIME_CHANGED, LATER_STILL)
      end
      nil
    })

    result, = watch_run(aws, stop_after: 2)

    assert_equal 0, result.code
    assert_includes result.err.string, "Detected file changes during deployment. Invoking 'ruby-cdk deploy' again"
    assert_equal 2, aws.cfn.calls_to(:update_stack).size
    assert_equal 0, result.err.string.scan("Detected change to").size, "the queue is announced by its own line, at no poll"
  end

  # --- the app file and its files breaking mid-edit

  def test_a_deleted_app_file_is_reported_as_unlink_and_the_watch_ends_cleanly
    aws = given_deployed(FUNCTION_APP)

    on_sleep = ->(poll) { File.delete(File.join(dir, "cdk.rb")) if poll == 1 }
    result, = watch_run(aws, stop_after: 2, on_sleep:)

    assert_equal 0, result.code
    assert_includes result.err.string, "Detected change to '#{File.join(dir, "cdk.rb")}' (type: unlink)"
    assert_includes result.err.string, "There is no app file at #{File.join(dir, "cdk.rb")}"
  end

  def test_a_vanished_asset_directory_is_reported_and_the_watch_ends_cleanly
    aws = given_deployed(ASSET_APP)

    on_sleep = ->(poll) { FileUtils.remove_entry(File.join(dir, "lambda")) if poll == 1 }
    result, = watch_run(aws, stop_after: 2, on_sleep:)

    assert_equal 0, result.code
    assert_match(/Detected change to '.*lambda\/index\.rb' \(type: unlink\)/, result.err.string)
    assert_includes result.err.string, "Cannot find asset directory at"
  end

  # --- the knobs

  def test_stop_after_zero_deploys_once_and_never_polls
    aws = given_deployed(FUNCTION_APP)

    result, polls = watch_run(aws)

    assert_equal 0, result.code
    assert_empty polls
    assert_empty aws.cfn.calls_to(:update_stack), "the app as it stands is the deployed one: skipped"
    assert_includes result.err.string, "Triggering initial 'ruby-cdk deploy'"
  end

  def test_the_interval_flag_reaches_the_poll
    aws = given_deployed(FUNCTION_APP)

    result, polls = watch_run(aws, stop_after: 2, interval: 2)

    assert_equal 0, result.code
    assert_equal [ 2.0, 2.0 ], polls
  end

  def test_no_hotswap_deploys_through_the_change_set
    aws = given_deployed(FUNCTION_APP)
    change_file(File.join(dir, "cdk.rb"), RUNTIME_CHANGED, LATER)

    result, = watch_run(aws, hotswap: false)

    assert_equal 0, result.code
    assert_equal 1, aws.cfn.calls_to(:create_change_set).size
    assert_equal 1, aws.cfn.calls_to(:execute_change_set).size
    assert_empty aws.cfn.calls_to(:update_stack)
    refute_includes result.err.string, "deliberately introduce CloudFormation drift", "no fast path, no drift warning"
  end

  # --- the command line, up to the loop

  def test_the_command_is_on_the_help
    result = cli("help", "watch")

    assert_equal 0, result.code
    assert_includes result.out.string, "Watch the app's files, and synth and deploy again on each change, hotswapping by default"
    assert_match(/--interval/, result.out.string)
    assert_match(/--no-hotswap/, result.out.string)
    assert_match(/--parameters/, result.out.string)
    assert_match(/--tags/, result.out.string)
    assert_match(/--exclusively/, result.out.string)
  end

  def test_a_missing_app_file_ends_the_command_before_any_loop
    result = cli("watch", aws: CliHelpers::NoAws.new)

    assert_equal 1, result.code
    assert_includes result.err.string, "There is no app file at #{File.join(dir, "cdk.rb")}"
  end

  def test_an_interval_that_is_not_a_positive_number_is_a_usage_error
    write_app(FUNCTION_APP)

    result = cli("watch", "--interval", "0", aws: CliHelpers::NoAws.new)

    assert_equal 1, result.code
    assert_includes result.err.string, "--interval takes a positive number of seconds, not 0"
    assert_includes result.err.string, "Run `ruby-cdk watch` again with --interval SECONDS, or without it for one second."
  end

  def test_the_hotswap_pair_is_refused_before_anything_runs
    write_app(FUNCTION_APP)
    aws = CliHelpers::FakeAws.new

    result = cli("watch", "--hotswap", "--hotswap-fallback", aws:)

    assert_equal 1, result.code
    assert_includes result.err.string, "Can not supply both --hotswap and --hotswap-fallback at the same time"
    assert_includes result.err.string, "Run `ruby-cdk watch` again with only one of the two flags."
    assert_empty aws.client_calls
  end

  def test_watch_recurses_into_nested_asset_subdirectories
    FileUtils.mkdir_p(File.join(dir, "lambda", "nested"))
    nested = File.join(dir, "lambda", "nested", "helper.rb")
    change_file(nested, "def helper; 1; end", LATER)
    aws = given_deployed(ASSET_APP)

    on_sleep = ->(poll) { change_file(nested, "def helper; 2; end", LATER_STILL) if poll == 1 }
    result, = watch_run(aws, stop_after: 1, on_sleep:)

    assert_equal 0, result.code
    assert_match(%r{Detected change to '.*lambda/nested/helper\.rb' \(type: change\)}, result.err.string)
  end

  def test_watch_explicit_hotswap_and_hotswap_fallback_flags
    aws = given_deployed(FUNCTION_APP)
    change_file(File.join(dir, "cdk.rb"), ROLE_CHANGED, LATER)

    hotswap_only, = watch_run(aws, hotswap: true)
    assert_equal 0, hotswap_only.code
    assert_empty aws.cfn.calls_to(:create_change_set), "explicit --hotswap does not fall back to a change set"

    fallback_aws = given_deployed(FUNCTION_APP)
    change_file(File.join(dir, "cdk.rb"), ROLE_CHANGED, LATER)
    fallback, = watch_run(fallback_aws, hotswap_fallback: true)
    assert_equal 0, fallback.code
    assert_equal 1, fallback_aws.cfn.calls_to(:create_change_set).size, "--hotswap-fallback falls back to a full deploy"
  end
end
