# frozen_string_literal: true

require "thor"
require_relative "version"
require_relative "core"
require_relative "synth"
require_relative "assets"
require_relative "deploy"
require_relative "diff"
require_relative "bootstrap"
require_relative "cli/io"
require_relative "cli/failure"
require_relative "cli/shell"
require_relative "cli/arguments"
require_relative "cli/context_options"
require_relative "cli/pairs"
require_relative "cli/selection"
require_relative "cli/session"
require_relative "cli/aws"
require_relative "cli/synth"
require_relative "cli/list"
require_relative "cli/validate"
require_relative "cli/diff"
require_relative "cli/drift"
require_relative "cli/lookup"
require_relative "cli/new"
require_relative "cli/operation"
require_relative "cli/bootstrap"
require_relative "cli/watch"
require_relative "cli/import"
require_relative "cli/report"

module RubyCdk
  # The command line. One executable, `ruby-cdk` (architecture section 11).
  #
  # This class is the edge of the command line. It declares the options and the
  # commands, hands each command to one object under RubyCdk::Cli that answers
  # with an exit code, and turns what was raised into a message and a code
  # (section 14). Nothing under it exits, prints to the real streams on its own
  # or builds a client: `main` is the one place that exits, and it is all that
  # `exe/ruby-cdk` calls.
  #
  # The CDK CLI is the reference for every option here (aws/aws-cdk-cli at
  # eca1b73d682d7763955bec30ab5dd52bbc4327b6, packages/aws-cdk/lib/cli/parse-command-line-arguments.ts):
  # the names it gives them, their short forms, and what they say they do.
  class CLI < Thor
    package_name "ruby-cdk"
    check_unknown_options!

    # Thor comes with a `tree` command of its own, which lists Thor classes.
    # It is not one of this tool's.
    remove_command :tree
    map.delete("-t")
    map.delete("--tree")

    # What Ctrl-C ends a command with: 128 and the number of SIGINT.
    INTERRUPTED = 130

    # --- the options every command takes (architecture section 11)

    class_option :app, type: :string, default: "cdk.rb", aliases: "-a",
      desc: "The app file, which creates exactly one RubyCdk::App. A relative path is read from the working directory"

    class_option :out, type: :string, default: App::DEFAULT_OUT_DIR, aliases: "-o",
      desc: "Directory the templates and manifest.json are written to. An App the app file creates with out_dir: keeps its own"

    class_option :profile, type: :string, desc: "The AWS profile that selects the credentials"

    class_option :region, type: :string,
      desc: "The AWS region the clients are built for. A stack with an env deploys only into that region"

    class_option :account, type: :string,
      desc: "The 12-digit account the credentials must be for. Required with --yes for a stack without env"

    class_option :context, type: :string, aliases: "-c", repeatable: true,
      desc: "A context value for the app, as KEY=VALUE. Repeat the option for several; the app reads them " \
        "through RubyCdk::App#context and RubyCdk::App#try_get_context"

    class_option :yes, type: :boolean, aliases: "-y", desc: "Deploy or destroy without asking for approval"

    class_option :force, type: :boolean, aliases: "-f",
      desc: "Deploy even when the template and the parameters are unchanged; with destroy, do not ask for confirmation; " \
        "with new, write into the directory named only when it is empty; with import, import when the template also " \
        "holds updates or deletes"

    class_option :quiet, type: :boolean, aliases: "-q", desc: "Print no progress, and for synth no template"

    class_option :verbose, type: :boolean, aliases: "-v",
      desc: "Say what the command decides, and print the backtrace of an error"

    class_option :json, type: :boolean, aliases: "-j",
      desc: "Print the result as JSON on standard output; what is for a person goes to standard error"

    class_option :color, type: :boolean,
      desc: "Use colour even when standard output is not a terminal. --no-color never uses it"

    # --- the commands

    desc "version", "Print the gem version"
    def version
      session.io.line(RubyCdk::VERSION)
      Cli::SUCCESS
    end
    map "--version" => :version

    desc "synth [STACK...]", "Synthesize the app into --out, and print the template of the stack when there is one"
    method_option :no_validate, type: :boolean,
      desc: "Skip the schema rules (V1 to V23). The tree's own rules (V2, V13) still run"
    def synth(*names)
      Cli::Synth.run(session, names)
    end

    desc "validate [STACK...]", "Report what the schema rules say about the templates, without writing anything"
    method_option :all, type: :boolean, desc: "Validate every stack of the app"
    method_option :strict_types, type: :boolean,
      desc: "An unknown resource type (rule V1) is an error, not a warning"
    def validate(*names)
      Cli::Validate.run(session, names)
    end

    desc "ls [STACK...]", "List the stacks of the app, one per line"
    method_option :long, type: :boolean, aliases: "-l", desc: "Show where each stack deploys"
    def ls(*names)
      Cli::List.run(session, names)
    end
    map "list" => :ls

    desc "deploy [STACK...]", "Deploy the stacks through CloudFormation change sets"
    method_option :all, type: :boolean, desc: "Deploy every stack of the app, dependencies first"
    method_option :exclusively, type: :boolean, aliases: "-e",
      desc: "Deploy only the stacks named, not the ones they depend on"
    method_option :execute, type: :boolean, default: true,
      desc: "Execute the change set. --no-execute leaves it to execute in the console"
    method_option :on_failure, type: :string, default: "DELETE",
      desc: "What CloudFormation does when a first deploy fails: DELETE, ROLLBACK or DO_NOTHING"
    method_option :parameters, type: :string,
      desc: "Template parameters for the deploy, as KEY=VALUE pairs separated by commas"
    method_option :tags, type: :string, desc: "Tags for the stacks, as KEY=VALUE pairs separated by commas"
    method_option :notification_arns, type: :array,
      desc: "ARNs of SNS topics that CloudFormation will notify with stack related events. " \
        "These will be added to ARNs specified with the 'notificationArns' stack property"
    method_option :rollback_trigger_alarm_arns, type: :array,
      desc: "ARNs of CloudWatch alarms that CloudFormation monitors during the deployment. If any alarm goes to ALARM state " \
        "the deployment is rolled back. A maximum of 5 can be specified. Alarms are treated as metric alarms " \
        "(AWS::CloudWatch::Alarm). Pass the single value 'none' to clear any rollback triggers previously configured on the stack"
    method_option :monitoring_time_minutes, type: :numeric,
      desc: "The number of minutes CloudFormation continues to monitor the rollback trigger alarms after the deployment " \
        "completes, before cleaning up old resources. Must be a whole number between 0 and 180. " \
        "Must be used together with --rollback-trigger-alarm-arns"
    method_option :import_existing_resources, type: :boolean,
      desc: "Indicates if the stack set imports resources that already exist"
    method_option :outputs_file, type: :string, aliases: "-O",
      desc: "File the outputs of each stack are written to, as JSON"
    method_option :previous_parameters, type: :boolean, default: true,
      desc: "A parameter that is not named again keeps the value the stack was last deployed with. " \
        "--no-previous-parameters: every parameter without a template default must be named on every deploy"
    method_option :hotswap, type: :boolean,
      desc: "Attempts to perform a 'hotswap' deployment, but does not fall back to a full deployment if that is not " \
        "possible. Instead, changes to any non-hotswappable properties are ignored. Do not use this in production environments"
    method_option :hotswap_fallback, type: :boolean,
      desc: "Attempts to perform a 'hotswap' deployment, which skips the change set and updates the stack directly, " \
        "and falls back to a full deployment if that is not possible. Do not use this in production environments"
    def deploy(*names)
      Cli::Operation.new(session, kind: :deploy).call(names)
    end

    desc "destroy [STACK...]", "Delete the stacks from CloudFormation"
    method_option :all, type: :boolean, desc: "Destroy every stack of the app, the depended-on ones last"
    method_option :exclusively, type: :boolean, aliases: "-e",
      desc: "Destroy only the stacks named, not the ones that depend on them"
    def destroy(*names)
      Cli::Operation.new(session, kind: :destroy).call(names)
    end

    desc "watch [STACK...]", "Watch the app's files, and synth and deploy again on each change, hotswapping by default"
    method_option :all, type: :boolean, desc: "Watch and deploy every stack of the app, dependencies first"
    method_option :exclusively, type: :boolean, aliases: "-e",
      desc: "Deploy only the stacks named, not the ones they depend on"
    method_option :parameters, type: :string,
      desc: "Template parameters for each deploy, as KEY=VALUE pairs separated by commas"
    method_option :tags, type: :string, desc: "Tags for the stacks, as KEY=VALUE pairs separated by commas"
    method_option :previous_parameters, type: :boolean, default: true,
      desc: "A parameter that is not named again keeps the value the stack was last deployed with. " \
        "--no-previous-parameters: every parameter without a template default must be named on every deploy"
    method_option :hotswap, type: :boolean,
      desc: "Attempts to perform a 'hotswap' deployment on every change, but does not fall back to a full deployment " \
        "if that is not possible. Instead, changes to any non-hotswappable properties are ignored. " \
        "'true' by default, use --no-hotswap to turn off"
    method_option :hotswap_fallback, type: :boolean,
      desc: "Attempts to perform a 'hotswap' deployment on every change, which skips the change set and updates the " \
        "stack directly, and falls back to a full deployment if that is not possible"
    method_option :interval, type: :numeric, default: 1,
      desc: "Seconds between two polls of the watched files"
    def watch(*names)
      Cli::Watch.run(session, names)
    end

    desc "import [STACK]", "Import existing resource(s) into the given STACK"
    method_option :execute, type: :boolean, default: true,
      desc: "Execute the change set. --no-execute leaves it to execute in the console"
    method_option :change_set_name, type: :string, desc: "Name of the CloudFormation change set to create"
    method_option :notification_arns, type: :array,
      desc: "ARNs of SNS topics that CloudFormation will notify with stack related events"
    method_option :record_resource_mapping, type: :string,
      desc: "Write the mapping of the resources to import to the identifiers they are imported under to this file, " \
        "and perform no import"
    method_option :resource_mapping, type: :string, aliases: "-m",
      desc: "A JSON file of { logical id => { property => value } } naming the physical resources to import, instead " \
        "of asking for each one. Can be run from scripts"
    method_option :resource_mapping_inline, type: :string,
      desc: "Inline JSON resource mapping, e.g. '{\"MyResource\":{\"TableName\":\"my-table\"}}'"
    def import(*names)
      Cli::Import.run(session, names)
    end

    desc "diff [STACK...]", "Show what would change in each stack, against the template that is deployed"
    method_option :all, type: :boolean, desc: "Diff every stack of the app, dependencies first"
    method_option :exclusively, type: :boolean, aliases: "-e",
      desc: "Diff only the stacks named, not the ones they depend on"
    method_option :fail, type: :boolean,
      desc: "Exit with 1 when a stack has differences: the same as --fail-on=any-change, and never given together with it. " \
        "Without it the command exits 0 either way, as the CDK's diff does"
    method_option :fail_on, type: :string, enum: Cli::Diff::FAIL_ON,
      desc: "Exit with 1 when the diff holds the kind of change named. any-change: any difference; broadening: a change that " \
        "broadens permissions; destructive: a resource replaced, destroyed or orphaned; never: nothing. Cannot be used with --fail"
    method_option :security_only, type: :boolean,
      desc: "Show only the security view: the IAM statements and the capability-affecting resources a deployment adds or " \
        "takes away. It is exact by resource type: every property name AWS publishes a policy document in is read, " \
        "where the CDK guesses from service metadata and warns that it may miss some"
    def diff(*names)
      Cli::Diff.run(session, names)
    end

    desc "drift [STACK...]", "Detect drifts in the given CloudFormation stack(s)"
    method_option :all, type: :boolean, desc: "Detect drift in every stack of the app, dependencies first"
    method_option :exclusively, type: :boolean, aliases: "-e",
      desc: "Detect drift only in the stacks named, not the ones they depend on"
    method_option :fail, type: :boolean,
      desc: "Fail with exit code 1 if drift is detected"
    def drift(*names)
      Cli::Drift.run(session, names)
    end

    desc "new PROJECT", "Create the directory PROJECT with the app scaffold: cdk.rb, one stack, the Gemfile and the git files"
    def new(project = nil)
      Cli::New.run(session, project)
    end

    desc "lookup", "Answer the context lookups the app reads (D-022) against AWS, and write them into cdk.context.json " \
      "beside the app file"
    def lookup(*names)
      Cli::Lookup.run(session, names)
    end

    desc "bootstrap", "Deploy the tool's asset bucket as the ruby-cdk-bootstrap stack"
    method_option :deployer, type: :string,
      desc: "ARN of the principal that reads the assets back out of the bucket. Nothing given: the account's own principals"
    def bootstrap
      Cli::Bootstrap.run(session)
    end

    no_commands do
      # What a command starts with: its session, built from what the edge was
      # given. Colour is decided here as the CDK decides it (cli.ts:74-83 in
      # aws-cdk-cli): --no-color, then --color, then whether standard output is
      # a terminal.
      def session
        parsed = Cli::Session.options_from(options)
        io = shell.io
        io.color = parsed.color.nil? ? io.terminal? : parsed.color
        io.verbose = !!parsed.verbose
        Cli::Session.new(command: current_command_chain.first.to_s, options: parsed, io:, aws: shell.aws)
      end
    end

    class << self
      # Help and usage errors name the executable, however the file was called.
      def basename
        "ruby-cdk"
      end

      # Exits with the command's exit code. The one place the command line
      # exits, and what `exe/ruby-cdk` calls.
      def main(argv = ARGV)
        exit run(argv)
      rescue Interrupt
        exit INTERRUPTED
      end

      # Runs the command line in this process and answers its exit code
      # (architecture section 14). io is where it writes; aws is the object that
      # builds its clients, which a test replaces so that none is ever built.
      def run(argv = ARGV, io: Cli::Io.standard, aws: Cli::Aws)
        words = Cli::Arguments.command_first(Array(argv), commands: all_commands.keys + map.keys, switches: class_options)
        named = words.first
        shell = Cli::Shell.new(io, aws)

        unless named && (command?(named) || !named.start_with?("-"))
          # No command was named. The CDK asks for one too (demandCommand(1),
          # parse-command-line-arguments.ts:1281 in aws-cdk-cli): the help, and exit 1.
          help(shell)
          io.failure("Run `ruby-cdk help COMMAND` to read about a command, for example `ruby-cdk help deploy`.")
          return Cli::USAGE
        end

        # A command named with a help flag prints its own help and succeeds,
        # as the CDK's parser answers `cdk deploy --help` (yargs, wired in
        # cli.ts of aws-cdk-cli). Thor answers `ruby-cdk help COMMAND` and
        # maps --help at the head of the line, but takes the flag after a
        # command for an unknown switch, which is what the audit found. All
        # four of Thor's own help flags are answered, not only the two the
        # audit named.
        if words.drop(1).any? { |word| Thor::HELP_MAPPINGS.include?(word) }
          command_help(shell, named)
          return Cli::SUCCESS
        end

        # Thor shifts the command's word off the array it is given.
        code = dispatch(nil, words, nil, shell:)
        # A command answers its exit code. Thor's own help answers whatever it printed with.
        code.is_a?(Integer) ? code : Cli::SUCCESS
      rescue Errno::EPIPE
        # Standard out was closed under the command, as by `head`: nothing more to write.
        Cli::SUCCESS
      rescue StandardError, ScriptError => e
        Cli.report(e, io:, command: command?(named) ? named : nil)
      end

      # True for a word that names a command, a command's alias, --version or -h.
      def command?(word)
        !!(word && (all_commands.key?(word.tr("-", "_")) || map.key?(word)))
      end
    end
  end
end
