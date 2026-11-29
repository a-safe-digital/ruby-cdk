# frozen_string_literal: true

# The second scenario of the AWS side of the harness: a Lambda function whose
# code is a zipped asset, deployed through `--hotswap` and
# `--hotswap-fallback` (architecture section 9), the engine's newest path. It
# had run by hand in the sandbox on 2026-11-29 and in no scenario; this one is
# what runs it against a CloudFormation on every push. This file is loaded by
# `rake integration` and by nothing else; `rake test` never sees it. It runs
# under the protocol of WF-5 (docs/06-workflows.md), as hello.rb does: the
# guard says who and where, the apps are built in this process with the guard's
# env and the integration prefix, and the teardown and the audit run however
# the legs ended.
#
# The fast path classifies a diff of the deployed template against the
# synthesized one, so every leg builds the stack again with other arguments and
# synthesizes another template: a change of a parameter's value alone, which is
# what hello's update carries, leaves the two templates equal and never
# reaches the fast path. And what was applied is read back through the port
# (get_template) and not only taken off the result: the result is the engine's
# account of itself, and that account is what this scenario exists to check.
# Every leg that deploys claims that the template CloudFormation holds is the
# one the leg synthesized, compared whole.
#
# The legs, each asserting what it claims:
#
#   a. bootstrap, twice: the first run creates `ruby-cdk-bootstrap` when it is
#      missing and leaves it, by design (WF-5: what persists), and the second
#      changes nothing. Then the stack is created through a change set, its
#      asset in the bucket first.
#   b. --hotswap with a change the fast path carries: applied, no fallback,
#      `swapped` names the function, the deployed template carries the change.
#   c. --hotswap with that change and one the fast path refuses: nothing is
#      applied, the carried half included; `non_hotswappable` names the refused
#      change, and the deployed template is still the one leg b synthesized.
#   d. the same change with --hotswap-fallback: it falls back, and the change
#      set carries both changes.
#   e. destroy, and the audit.
#
# A failed claim stops the scenario, and the teardown still runs.

require "ruby_cdk"
require_relative "../guard"
require_relative "../runner"
require_relative "../apps/hotswap"
require "ruby_cdk/bootstrap"
require "ruby_cdk/deploy"
require "ruby_cdk/deploy/sdk_adapters"

module Integration
  module Aws
    module_function

    # The whole protocol, in the order WF-5 puts it, with the legs above
    # between the guard and the teardown.
    def lambda_hotswap
      clients = RubyCdk::Deploy::Sdk.clients(profile: ENV.fetch("RUBY_CDK_AWS_PROFILE"),
        region: ENV.fetch("RUBY_CDK_ALLOW_REGION"))
      guard = Guard.new(port: clients.cfn)
      puts guard

      runner = Runner.new(client: clients.cfn)
      output = RubyCdk::Deploy::Output::Human.new
      deployer = RubyCdk::Deploy::Deployer.new(client: clients.cfn, store: clients.store, output:)
      unattended = { yes: true, account: guard.allow_account, profile: guard.profile }
      # What the last two legs change: the role's description, which the fast
      # path refuses, and the function's, which it carries when it comes alone.
      role_description = "the role's description, changed by the integration scenario"
      function_description = "the function's description, changed by the integration scenario"
      apps = []

      begin
        # a. The asset bucket, then the stack. Bootstrap answers :deployed
        # where it created the stack and :no_changes where the stack was
        # already there, so the first run passes on a fresh account and on one
        # bootstrapped before; the second proves the leg idempotent either way.
        bootstrapped = bootstrap(clients, guard, output, unattended)
        puts "integration: #{bootstrapped.stack_name}: bootstrapped: #{bootstrapped.outcome} (exit code #{bootstrapped.exit_code})"
        expect(bootstrapped.exit_code, 0, "the bootstrap leg: exit code")
        unless bootstrapped.outcome == :deployed || bootstrapped.outcome == :no_changes
          raise RubyCdk::PreconditionError, "integration: the bootstrap leg: outcome: expected :deployed or :no_changes, " \
            "got #{bootstrapped.outcome.inspect}"
        end
        again = bootstrap(clients, guard, output, unattended)
        puts "integration: #{again.stack_name}: bootstrapped again: #{again.outcome} (exit code #{again.exit_code})"
        expect(again.exit_code, 0, "the bootstrap leg, run again: exit code")
        expect(again.outcome, :no_changes, "the bootstrap leg, run again: outcome")

        created_stack, created_template, created = leg(runner, deployer, clients, apps, guard, unattended, "created", memory_size: 128)
        expect(created.outcome, :deployed, "the create leg: outcome")
        expect(created.hotswap, nil, "the create leg: a change-set deploy carries no hotswap facts")
        expect(created.changes.map(&:logical_id).sort,
          [ created_stack.role.logical_id, created_stack.function.log_group.logical_id, created_stack.function.logical_id ].sort,
          "the create leg: the resources of the change set")
        created_deployed = deployed_template(clients.cfn, created_stack)
        expect_deployed(created_deployed, created_template, "the create leg")
        # The code the deployed template names is in the bucket, as the object
        # store says itself, whatever the uploader counted.
        code = created_deployed.dig("Resources", created_stack.function.logical_id, "Properties", "Code")
        expect(clients.store.object_exists?(code["S3Bucket"], code["S3Key"], expected_owner: guard.identity.account), true,
          "the create leg: the asset in the bucket")

        # b. A change the fast path carries, applied with --hotswap.
        hotswap_stack, hotswap_template, hotswapped = leg(runner, deployer, clients, apps, guard, unattended.merge(hotswap: true),
          "hotswapped", memory_size: 256)
        expect(hotswapped.outcome, :deployed, "the hotswap leg: outcome")
        expect(hotswapped.hotswap.mode, "hotswap-only", "the hotswap leg: mode")
        expect(hotswapped.hotswap.fell_back, false, "the hotswap leg: fell back")
        expect(hotswapped.hotswap.swapped.map(&:to_h), swapped_functions(hotswap_stack), "the hotswap leg: swapped")
        expect(hotswapped.hotswap.non_hotswappable, [], "the hotswap leg: non_hotswappable")
        expect_deployed(deployed_template(clients.cfn, hotswap_stack), hotswap_template, "the hotswap leg")
        # `swapped` names the function by the name the template writes, and
        # that is the function CloudFormation made.
        expect(physical_id_of(clients.cfn, hotswap_stack, hotswap_stack.function.logical_id), hotswap_stack.function.function_name,
          "the hotswap leg: the physical name of the function")

        # c. The refused change together with another the fast path carries:
        # --hotswap applies nothing, and the stack is as leg b left it.
        offered = { memory_size: 256, description: function_description, role_description: role_description }
        ignored_stack, ignored_template, ignored = leg(runner, deployer, clients, apps, guard, unattended.merge(hotswap: true),
          "hotswap with a refused change", **offered)
        expect(ignored.outcome, :no_changes, "the refused leg: outcome")
        expect(ignored.hotswap.mode, "hotswap-only", "the refused leg: mode")
        expect(ignored.hotswap.fell_back, false, "the refused leg: fell back")
        expect(ignored.hotswap.swapped, [], "the refused leg: swapped")
        expect(ignored.hotswap.non_hotswappable.map(&:to_h), refused_changes(ignored_stack), "the refused leg: non_hotswappable")
        expect(ignored_template == hotswap_template, false, "the refused leg: synthesized a template other than the hotswap leg's")
        expect_deployed(deployed_template(clients.cfn, ignored_stack), hotswap_template,
          "the refused leg: the deployed template is still the one the hotswap leg synthesized")

        # d. The same change, with --hotswap-fallback: the change set carries
        # it whole.
        fallback_stack, fallback_template, fallback = leg(runner, deployer, clients, apps, guard, unattended.merge(hotswap_fallback: true),
          "hotswap-fallback with the same change", **offered)
        expect(fallback.outcome, :deployed, "the fallback leg: outcome")
        expect(fallback.hotswap.mode, "fall-back", "the fallback leg: mode")
        expect(fallback.hotswap.fell_back, true, "the fallback leg: fell back")
        expect(fallback.hotswap.swapped, [], "the fallback leg: swapped")
        expect(fallback.hotswap.non_hotswappable.map(&:to_h), refused_changes(fallback_stack), "the fallback leg: non_hotswappable")
        expect(fallback.changes.map(&:logical_id).sort, [ fallback_stack.role.logical_id, fallback_stack.function.logical_id ].sort,
          "the fallback leg: the resources of the change set")
        expect_deployed(deployed_template(clients.cfn, fallback_stack), fallback_template, "the fallback leg")
      ensure
        # e. Teardown runs however the legs ended, and the audit decides
        # whether the run may claim to have left nothing behind. The bootstrap
        # stack is not among these: it stays, by design.
        apps.flat_map(&:stacks).map(&:stack_name).uniq.each { |name| runner.destroy(name) }
        runner.audit
      end
    end

    # `ruby-cdk bootstrap` as the command line runs it: the component's stack,
    # built in an App of its own with the guard's env, checked before anything
    # is created and deployed through the engine. Answers the DeployResult.
    def bootstrap(clients, guard, output, options)
      RubyCdk::Bootstrap.run(app: RubyCdk::App.new(env: guard.env), clients:, output:,
        options: RubyCdk::Deploy::DeployOptions.new(**options))
    end

    # One leg: the app built in this process with the arguments the leg varies
    # and recorded for the teardown, synthesized, its assets uploaded, and
    # deployed with the options given. Answers [ stack, the template it
    # synthesized, result ]. A stack is refused before any request when it
    # would deploy outside allow_region, and a non-zero exit code stops the
    # scenario there.
    def leg(runner, deployer, clients, apps, guard, options, what, **changes)
      app = RubyCdk::App.new(**runner.app_options(guard.env)) do |integration|
        Integration::Apps::Hotswap.new(integration, "lambda", **changes)
      end
      apps << app
      manifest = app.synth
      entry = manifest.entries.first
      stack = app.stacks.find { |candidate| candidate.stack_name == entry.name }
      region = stack.env&.region || guard.allow_region
      unless region == guard.allow_region
        raise RubyCdk::PreconditionError, "#{entry.name} would deploy to #{region}, and the run allowlists #{guard.allow_region}"
      end

      # The deploy step of architecture section 8, as the command line runs it
      # before any change set: the stack's assets are in their bucket first.
      published = RubyCdk::Assets.publish(stack, store: clients.store, owner: guard.identity.account)
      bytes = File.binread(File.join(manifest.out_dir, entry.template))
      result = deployer.deploy(stack:, template: bytes, identity: guard.identity, options: RubyCdk::Deploy::DeployOptions.new(**options))
      puts "integration: #{entry.name}: #{what}: #{result.outcome} (exit code #{result.exit_code}; " \
        "#{published[:uploaded]} asset(s) uploaded, #{published[:skipped]} already in the bucket)"
      raise RubyCdk::PreconditionError, "#{entry.name} ended with exit code #{result.exit_code}" unless result.exit_code.zero?

      [ stack, JSON.parse(bytes), result ]
    end

    # The template CloudFormation holds for the stack, read through the port
    # and parsed: what was applied, whatever the engine says it did.
    def deployed_template(client, stack)
      JSON.parse(client.get_template(stack.stack_name))
    end

    # The claim of every leg that deploys: the template read back is the one
    # expected, compared whole. A difference is raised with the diff of what
    # CloudFormation holds against what was expected.
    def expect_deployed(deployed, expected, claim)
      return if deployed == expected

      raise RubyCdk::PreconditionError, "integration: #{claim}: the template CloudFormation holds is not the one expected. " \
        "Deployed against expected:\n#{RubyCdk::Diff.render(RubyCdk::Diff.of(deployed, expected))}"
    end

    # The physical ID of one resource of the stack, from the resources
    # CloudFormation lists for the stack's ID.
    def physical_id_of(client, stack, logical_id)
      id = client.stack_info(stack.stack_name).id
      client.list_resources(id).find { |resource| resource.logical_id == logical_id }&.physical_id
    end

    # What the result's `swapped` is when the fast path carried the function of
    # this stack and nothing else.
    def swapped_functions(stack)
      [ { logical_id: stack.function.logical_id, resource_type: "AWS::Lambda::Function", name: stack.function.function_name } ]
    end

    # What the result's `non_hotswappable` is when the role of this stack is
    # the change the fast path refused, with the CDK's reason.
    def refused_changes(stack)
      [ { logical_id: stack.role.logical_id, resource_type: "AWS::IAM::Role",
          reason: "This resource type is not supported for hotswap deployments" } ]
    end

    # A leg's claim: it raises unless actual is expected, and the message names
    # the leg, the claim and both values.
    def expect(actual, expected, claim)
      return if actual == expected

      raise RubyCdk::PreconditionError, "integration: #{claim}: expected #{expected.inspect}, got #{actual.inspect}"
    end
  end
end
