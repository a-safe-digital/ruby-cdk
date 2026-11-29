# frozen_string_literal: true

# The AWS side of the harness, for Wave 1's `examples/hello`. This file is
# loaded by `rake integration` and by nothing else; `rake test` never sees it.
# It and lambda.rb, beside it, are the only places in the repository that call
# AWS, and they run only under WF-5 (docs/06-workflows.md): the owner has
# approved the run, and the three variables of the protocol are in the
# environment. `rake integration` fails closed when any of the three is
# missing, before anything is loaded that could reach AWS.

require "ruby_cdk"
require_relative "../guard"
require_relative "../runner"
require "ruby_cdk/deploy"
require "ruby_cdk/deploy/sdk_adapters"
# The example sits at the repository root: from test/integration/aws/ that is
# three directories up.
require_relative "../../../examples/hello/hello/stack"

module Integration
  module Aws
    module_function

    # The whole protocol, in the order WF-5 puts it: the guard says who and
    # where, the app is built with the guard's env and the integration prefix,
    # everything deploys, and the teardown runs however the deploys ended.
    #
    # Three deploys, because they are three different paths through the engine:
    # the stack is created, then updated through a change set, then deployed
    # again with nothing changed. The scenario only ever created a stack until
    # 2026-11-29, when the first update ever run against a real stack failed:
    # the engine waited for an earlier change set of the same name and took as
    # gone only an error whose message said "not found", where AWS -- and the
    # emulator, which answers as AWS does here -- says "does not exist". Every
    # test was green, and so was this scenario, on every push.
    def hello
      clients = RubyCdk::Deploy::Sdk.clients(profile: ENV.fetch("RUBY_CDK_AWS_PROFILE"),
        region: ENV.fetch("RUBY_CDK_ALLOW_REGION"))
      guard = Guard.new(port: clients.cfn)
      puts guard

      runner = Runner.new(client: clients.cfn)
      app = RubyCdk::App.new(**runner.app_options(guard.env)) do |integration|
        Hello::Stack.new(integration, "hello")
      end

      manifest = app.synth
      puts "integration: synthesized #{manifest.entries.length} stack(s) into #{manifest.out_dir}"

      identity = clients.cfn.resolve_identity
      deployer = RubyCdk::Deploy::Deployer.new(client: clients.cfn, store: clients.store,
        output: RubyCdk::Deploy::Output::Human.new)
      options = RubyCdk::Deploy::DeployOptions.new(yes: true, account: guard.allow_account, profile: guard.profile)
      # The update: the same template and another value for the stack's
      # parameter, which is what a deploy after the first usually carries.
      updated = RubyCdk::Deploy::DeployOptions.new(yes: true, account: guard.allow_account, profile: guard.profile,
        parameters: { "Versioning" => "Enabled" })

      begin
        created = deploy_all(deployer, app, manifest, identity, options, guard.allow_region, "created")
        created.each do |result|
          raise RubyCdk::PreconditionError, "#{result.stack_name}: a creation ended with #{result.outcome}" unless result.outcome == :deployed
        end

        changed = deploy_all(deployer, app, manifest, identity, updated, guard.allow_region,
          "updated with Versioning=Enabled")
        changed.each do |result|
          raise RubyCdk::PreconditionError, "#{result.stack_name}: the update ended with #{result.outcome}" unless result.outcome == :deployed
        end

        unchanged = deploy_all(deployer, app, manifest, identity, updated, guard.allow_region,
          "deployed again with nothing changed")
        unchanged.each do |result|
          raise RubyCdk::PreconditionError, "#{result.stack_name}: the third deploy ended with #{result.outcome}" unless result.outcome == :no_changes
        end
      ensure
        # Teardown runs however the deploys ended, and the audit decides
        # whether the run may claim to have left nothing behind.
        app.stacks.each { |stack| runner.destroy(stack.stack_name) }
        runner.audit
      end
    end

    # Deploys every stack of the manifest with the options given, and answers
    # the results. A stack is refused before any request when it would deploy
    # outside allow_region, and a non-zero exit code stops the scenario there:
    # the stack is in a state the next leg would only confuse.
    def deploy_all(deployer, app, manifest, identity, options, allow_region, what)
      manifest.entries.map do |entry|
        stack = app.stacks.find { |candidate| candidate.stack_name == entry.name }
        region = stack.env&.region || allow_region
        unless region == allow_region
          raise RubyCdk::PreconditionError, "#{entry.name} would deploy to #{region}, and the run allowlists #{allow_region}"
        end

        result = deployer.deploy(stack:, template: File.binread(File.join(manifest.out_dir, entry.template)),
          identity:, options:)
        puts "integration: #{entry.name}: #{what}: #{result.outcome} (exit code #{result.exit_code})"
        raise RubyCdk::PreconditionError, "#{entry.name} ended with exit code #{result.exit_code}" unless result.exit_code.zero?

        result
      end
    end
  end
end
