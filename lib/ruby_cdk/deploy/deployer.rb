# frozen_string_literal: true

require "json"
require_relative "ports"
require_relative "errors"
require_relative "poller"
require_relative "capabilities"
require_relative "parameters"
require_relative "states"
require_relative "hotswap"

module RubyCdk
  module Deploy
    # The option checks the CDK makes when a deploy starts, before it asks
    # CloudFormation for anything (cdk-toolkit.ts:2469-2475 and
    # util/cloudformation.ts, in aws/aws-cdk-cli at
    # f7c9dca95f440a076c2abd61b66b984624b8548e). The engine runs them where
    # its options are built, and the command line builds its options before
    # it builds a client: a bad value is a usage error and never a request.
    module Checks
      # validateSnsTopicArn: the five segments, the service, and one resource
      # segment of letters, numbers, hyphens and underscores, in any case.
      # Topics in every partition are taken.
      SNS_PARTITION = /\Aaws(-[a-z]+)*\z/
      SNS_REGION = /\A[a-z0-9-]+\z/
      SNS_ACCOUNT = /\A[0-9]+\z/
      SNS_RESOURCE = /\A[a-z0-9_-]+\z/i

      # validateCloudWatchAlarmArn: metric and composite alarms, in any case.
      ALARM_ARN = /\Aarn:[a-z0-9-]+:cloudwatch:[a-z0-9-]+:[0-9]+:alarm:.+\z/i

      # The most CloudFormation takes of each kind
      # (util/cloudformation.ts:24-31).
      MAX_ROLLBACK_TRIGGERS = 5
      MAX_MONITORING_TIME_IN_MINUTES = 180

      module_function

      # The ARNs of the SNS topics CloudFormation notifies, as they were
      # given. nil is not given: the request carries no NotificationARNs, and
      # whatever the stack has is left alone.
      def notification_arns(arns)
        return nil if arns.nil?

        arns.each do |arn|
          prefix, partition, service, region, account, *resource = arn.to_s.split(":")
          valid = prefix == "arn" && SNS_PARTITION.match?(partition) && service == "sns" && SNS_REGION.match?(region) &&
            SNS_ACCOUNT.match?(account) && resource.length == 1 && SNS_RESOURCE.match?(resource.first)
          next if valid

          Kernel.raise RubyCdk::UsageError, "Notification arn #{arn.inspect} is not a valid arn for an SNS topic. Nothing was deployed.\n" \
            "Run the command again with ARNs of the form arn:PARTITION:sns:REGION:ACCOUNT:TOPIC."
        end
        arns
      end

      # The rollback configuration as it was given, validated as the CDK
      # validates it (util/cloudformation.ts, toCloudFormationRollbackConfiguration):
      # at most five triggers, each a CloudWatch alarm ARN, and a monitoring
      # time that is a whole number of minutes between 0 and 180. nil is not
      # given: the request carries no RollbackConfiguration, and the triggers
      # the stack has are left alone.
      def rollback_configuration(config)
        return nil if config.nil?

        triggers = config.triggers || []
        if triggers.length > MAX_ROLLBACK_TRIGGERS
          Kernel.raise RubyCdk::UsageError, "a maximum of #{MAX_ROLLBACK_TRIGGERS} rollback triggers can be specified, " \
            "got #{triggers.length}. Nothing was deployed.\n" \
            "Run the command again with at most #{MAX_ROLLBACK_TRIGGERS} alarm ARNs."
        end

        triggers.each do |arn|
          next if ALARM_ARN.match?(arn.to_s)

          Kernel.raise RubyCdk::UsageError, "rollback trigger arn #{arn.inspect} is not a valid CloudWatch alarm arn. " \
            "Nothing was deployed.\n" \
            "Run the command again with ARNs of the form arn:PARTITION:cloudwatch:REGION:ACCOUNT:alarm/NAME."
        end

        monitoring = config.monitoring_time_in_minutes
        if !monitoring.nil? && (!monitoring.is_a?(Integer) || monitoring.negative? || monitoring > MAX_MONITORING_TIME_IN_MINUTES)
          Kernel.raise RubyCdk::UsageError, "monitoring time must be a whole number between 0 and #{MAX_MONITORING_TIME_IN_MINUTES} minutes, " \
            "got #{monitoring.inspect}. Nothing was deployed.\n" \
            "Run the command again with a whole number of minutes."
        end

        config
      end
    end

    # What a deploy or a destroy may do.
    class DeployOptions
      attr_reader :parameters, :tags, :yes, :no_execute, :on_failure, :no_rollback, :outputs_file, :account, :force, :profile,
        :hotswap, :hotswap_fallback, :use_previous_parameters, :notification_arns, :rollback_configuration, :import_existing_resources

      # force deploys even when the template and the parameters are unchanged.
      # profile is the name of the credential profile; it is shown on the target
      # line and selects nothing here, because the client was built with it.
      # hotswap and hotswap_fallback are the CDK's --hotswap (a fast path that
      # ignores what it cannot apply) and --hotswap-fallback (the fast path
      # that hands the deploy to the change set when it cannot apply it).
      #
      # use_previous_parameters is the CDK's --previous-parameters: a parameter
      # that is not given again keeps the value the stack has, sent as
      # use_previous_value. Without it every parameter is resolved from what
      # is given and from the template's default, and one with neither is an
      # error. It is on by default, as the CDK's flag is (cli.ts:497 and
      # parse-command-line-arguments.ts:583-587 in aws-cdk-cli at
      # f7c9dca95f440a076c2abd61b66b984624b8548e); only the CDK's deployStack
      # call itself documents false (deploy-stack.ts:170-177), and every
      # caller passes the flag through.
      #
      # notification_arns is the CDK's --notification-arns: the SNS topics
      # CloudFormation notifies, sent as NotificationARNs on the change set
      # and on the direct update alike (deploy-stack.ts, commonPrepareOptions).
      # nil is the flag not given: the field is not sent, and whatever the
      # stack carries is left alone (cdk-toolkit.ts:2462-2466). What is given
      # is validated as the CDK validates it (Checks).
      #
      # rollback_configuration is the CDK's rollback-configuration option
      # (deployments.ts:74), built at its command line from
      # --rollback-trigger-alarm-arns and --monitoring-time-minutes: the
      # CloudWatch alarms CloudFormation monitors while the operation runs,
      # and the minutes it keeps watching after. nil is the flags not given:
      # the field is not sent, and the triggers the stack has are left alone
      # (deploy-stack.ts:1012-1019). What is given is validated as the CDK
      # validates it (Checks).
      #
      # import_existing_resources is the CDK's --import-existing-resources
      # (parse-command-line-arguments.ts:558-562, default false): the change
      # set imports resources that already exist instead of failing on them.
      # It is a field of the CreateChangeSet only, never of the direct
      # update, as in the CDK (deploy-stack.ts:640; its --method=direct
      # refuses the flag, cli.ts:905-908).
      def initialize(parameters: {}, tags: {}, yes: false, no_execute: false, on_failure: :delete, no_rollback: false, outputs_file: nil, account: nil,
        force: false, profile: nil, hotswap: false, hotswap_fallback: false, use_previous_parameters: true, notification_arns: nil,
        rollback_configuration: nil, import_existing_resources: false)
        @parameters = parameters
        @tags = tags
        @yes = yes
        @no_execute = no_execute
        @on_failure = on_failure
        @no_rollback = no_rollback
        @outputs_file = outputs_file
        @account = account
        @force = force
        @profile = profile
        @hotswap = hotswap
        @hotswap_fallback = hotswap_fallback
        @use_previous_parameters = use_previous_parameters
        @notification_arns = Checks.notification_arns(notification_arns)
        @rollback_configuration = Checks.rollback_configuration(rollback_configuration)
        @import_existing_resources = !!import_existing_resources
      end
    end

    # What --hotswap did on one deploy, for the deploy result and --json. mode
    # is the CDK's HotswapMode word; fell_back says the change set carried the
    # deploy after the fast path could not; swapped and non_hotswappable are
    # the classification's two lists.
    HotswapFacts = Struct.new(:mode, :fell_back, :swapped, :non_hotswappable, keyword_init: true)

    # What came out of a deploy or a destroy. :destroyed is a destroy that
    # deleted the stack; the CDK tells the two apart as well.
    class DeployResult
      OUTCOMES = %i[deployed no_changes not_executed rejected failed destroyed].freeze

      attr_reader :stack_name, :stack_id, :outcome, :changes, :outputs, :exit_code, :hotswap

      # hotswap carries the HotswapFacts of a deploy that ran with --hotswap or
      # --hotswap-fallback, and nil for every other one.
      def initialize(stack_name:, outcome:, stack_id: nil, changes: [], outputs: {}, exit_code: 0, hotswap: nil)
        raise ArgumentError, "unknown outcome #{outcome.inspect}" unless OUTCOMES.include?(outcome)

        @stack_name = stack_name
        @stack_id = stack_id
        @outcome = outcome
        @changes = changes
        @outputs = outputs
        @exit_code = exit_code
        @hotswap = hotswap
      end
    end

    # A resource a destroy will not delete, because its DeletionPolicy keeps it.
    RetainedResource = Struct.new(:logical_id, :resource_type, :deletion_policy, keyword_init: true)

    # Deploys stacks through change sets and destroys them. Talks to AWS only
    # through the two ports.
    #
    # The flow is architecture section 9. It raises for exit codes 1, 3 and 4
    # and returns a DeployResult for everything else: a stack operation that
    # failed or rolled back is a result with outcome :failed and exit code 5,
    # after the resources that failed have been printed.
    class Deployer
      # Change set names are unique per stack, so the one a previous --no-execute
      # left behind is removed before a new one takes its name.
      CHANGE_SET_NAME = "ruby-cdk-deploy-change-set"

      # The name of an import's change set, kept for the same reason a
      # deploy's is.
      IMPORT_CHANGE_SET_NAME = "ruby-cdk-import-change-set"

      # CloudFormation takes at most this many bytes of template in a request.
      INLINE_TEMPLATE_LIMIT = 51_200

      # OnStackFailure, by the name of the option, in either case.
      ON_FAILURE = { "delete" => "DELETE", "rollback" => "ROLLBACK", "do_nothing" => "DO_NOTHING" }.freeze

      # A change set in one of these is still being created.
      CREATING_STATUSES = %w[CREATE_PENDING CREATE_IN_PROGRESS].freeze

      # The reasons CloudFormation gives when a change set has nothing to do,
      # matched as prefixes, as the CDK matches them (changeSetHasNoChanges):
      # the two the CDK reads, and the code of its early validation.
      NO_CHANGE_REASONS = [
        "The submitted information didn't contain changes.",
        "No updates are to be performed.",
        "NoChangesInUpdateSet"
      ].freeze

      # Right after an execution DescribeStacks can still answer the status
      # from before it. The CDK gives that read three chances to catch up.
      STALE_REVIEW_READS = 3

      # A creation that failed and rolled back this far. The next deploy deletes the stack first.
      FAILED_CREATION_STATUSES = %w[ROLLBACK_COMPLETE ROLLBACK_FAILED].freeze

      # The statuses in which an operation SUCCEEDED. It is not the same
      # question as whether the stack is stable: UPDATE_ROLLBACK_COMPLETE is a
      # stable stack, one that can be updated again, and it is how an update
      # that failed ends. This is the CDK's isDeploySuccess.
      DEPLOYED_STATUSES = %w[CREATE_COMPLETE UPDATE_COMPLETE IMPORT_COMPLETE].freeze

      # The stack itself, in its own events.
      STACK_TYPE = "AWS::CloudFormation::Stack"

      # The DeletionPolicy values under which a deleted stack leaves a resource behind.
      RETAINING_POLICIES = %w[Retain RetainExceptOnCreate Snapshot].freeze

      # poller waits for a change set to be created; operation_poller follows a
      # stack operation. Both take a Poller, so a test never waits.
      # template_publisher places a template that does not fit a request in the
      # stack's asset bucket: a callable of (stack, template body) that answers
      # the URL to deploy by (architecture §8). The command line wires it; nil,
      # and a template above the limit is refused before any request.
      def initialize(client:, store:, output:, poller: Poller.change_set, operation_poller: Poller.operation, template_publisher: nil)
        @client = client
        @store = store
        @output = output
        @poller = poller
        @operation_poller = operation_poller
        @template_publisher = template_publisher
        @events_unavailable = false
      end

      # stack is the stack: anything that answers stack_name, env,
      # termination_protection and tags. template is the template as JSON text.
      # identity is who the credentials are for, from the client.
      #
      # The default is the change set (D-010, architecture section 9). With
      # --hotswap or --hotswap-fallback the deploy first evaluates what the
      # template would change, and applies it with update_stack directly when
      # every change is one the fast path carries; anything else falls back to
      # the change set (--hotswap-fallback) or is reported and ignored
      # (--hotswap), as the CDK's two flags do.
      def deploy(stack:, template:, identity:, options:)
        name = stack.stack_name
        check_account(name, stack, identity, options)

        body = parse_template(template)
        ensure_template_placeable(template)
        on_failure = on_failure_code(options.on_failure)
        capabilities = Capabilities.for(body)
        tags = tags_of(stack.tags, options.tags)

        show_target(identity, options)

        state, info = prepare_stack(name, client.stack_state(name))
        # The parameters are built once the stack has been looked up, as the
        # CDK builds them after its lookup (deploy-stack.ts:296-301 at
        # f7c9dca95f440a076c2abd61b66b984624b8548e, in aws/aws-cdk-cli): with
        # --previous-parameters, a parameter that is not given again keeps the
        # value the stack has (UsePreviousValue), so a NoEcho value comes back
        # masked and is sent back masked, and a deploy with nothing new is
        # recognised as such; without it, the stack's values are not offered
        # and a parameter without a value or a default is an error, as for a
        # stack that does not exist yet.
        deployed_parameters = info ? client.stack_parameters(info.id || name) : nil
        parameters = Parameters.new(body, options.parameters,
          deployed: options.use_previous_parameters ? deployed_parameters : nil)

        if state == :stable && unchanged?(name, info, body, parameters, tags, options, deployed_parameters)
          if options.hotswap || options.hotswap_fallback
            # The CDK's skip line for a hotswap deploy (deploy-stack.ts:307-314
            # at f7c9dca95f440a076c2abd61b66b984624b8548e). Nothing is
            # evaluated: the template and the parameters and the tags are the
            # ones the stack already has.
            output.announce("✨ hotswap deployment skipped - no changes were detected (use --force to override)")
          end
          reconcile_protection(info.id || name, info.termination_protection, stack.termination_protection)
          deliver_outputs(info, options, name)
          return hotswap_guarded(options,
            DeployResult.new(stack_name: name, stack_id: info.id, outcome: :no_changes, outputs: outputs_of(info)),
            HotswapFacts.new(mode: hotswap_mode(options), fell_back: false, swapped: [], non_hotswappable: []))
        end

        if options.hotswap || options.hotswap_fallback
          result, facts = hotswap_deployment(stack, name, info, template, parameters, tags, capabilities, identity, options)
          return result if result

          return with_hotswap_facts(
            change_set_deploy(stack, name, state, info, template, parameters, tags, capabilities, on_failure, identity, options),
            facts
          )
        end

        change_set_deploy(stack, name, state, info, template, parameters, tags, capabilities, on_failure, identity, options)
      end

      # --hotswap and --hotswap-fallback: the fast path. Everything here is
      # the CDK's flow (hotswap-deployments.ts and deploy-stack.ts at
      # f7c9dca95f440a076c2abd61b66b984624b8548e): read the deployed template,
      # classify the diff, and apply it only when there is nothing in it the
      # fast path cannot carry. Answers [result, facts]; a nil result hands the
      # deploy to the change set below, with the facts its result is to carry.
      def hotswap_deployment(stack, name, info, template, parameters, tags, capabilities, identity, options)
        mode = hotswap_mode(options)
        target = info&.id || name

        plan = evaluated_plan(target, name, template)
        unless plan
          # The CDK catches its evaluation failure here and says this
          # (deploy-stack.ts:379-383), then falls back -- or, without a
          # fallback, deploys nothing.
          output.announce("Could not perform a hotswap deployment, because the CloudFormation template could not be resolved.")
          unless options.hotswap_fallback
            return [ hotswap_result(name, info, :no_changes, mode),
              HotswapFacts.new(mode: mode, fell_back: false, swapped: [], non_hotswappable: []) ]
          end

          return [ nil, HotswapFacts.new(mode: mode, fell_back: true, swapped: [], non_hotswappable: []) ]
        end

        if plan.rejected.any?
          report_rejected(plan, mode)
          if options.hotswap_fallback
            output.announce("Could not perform a hotswap deployment, as the stack #{name} contains non-Asset changes")
            output.announce("Falling back to doing a full deployment")
            return [ nil, HotswapFacts.new(mode: mode, fell_back: true, swapped: [], non_hotswappable: plan.rejected) ]
          end

          # --hotswap ignores what it cannot apply, and applies nothing here:
          # the one update_stack the fast path has carries the whole template,
          # so a mixed diff is applied either whole or not at all (section 21).
          return [ hotswap_result(name, info, :no_changes, mode, non_hotswappable: plan.rejected),
            HotswapFacts.new(mode: mode, fell_back: false, swapped: [], non_hotswappable: plan.rejected) ]
        end

        if plan.swapped.empty?
          # An empty diff never reaches here (the skip rule catches it), so
          # this is a diff of nothing but ignored annotations -- the CDK's
          # noOp deploy (hotswap-deployments.ts:146).
          return [ hotswap_result(name, info, :no_changes, mode),
            HotswapFacts.new(mode: mode, fell_back: false, swapped: [], non_hotswappable: []) ]
        end

        output.announce("\n✨ hotswapping resources:")
        plan.swapped.each { |function| output.announce("   ✨ #{Hotswap.resource_text(function)}") }

        unless approved?(options, "Hotswap these changes to stack #{name} in account #{identity.account} (#{identity.region})?")
          raise ApprovalRequired, "Approval for the hotswap of stack #{name} was not given, so nothing was applied.\n" \
            "Run the command again in a terminal to approve it, or with --yes to deploy without asking."
        end

        # A template too large for a request is placed in the bucket, and the
        # update carries its URL instead of its body, as the change set does.
        # The update names the stack the way the CDK's direct deployment does,
        # by its name; the events are followed by its ID.
        template_url = place_template(stack, template)
        begin
          client.update_stack(name, template: template_url ? nil : template, template_url: template_url,
            parameters: parameters.api, tags: tags, capabilities: capabilities, notification_arns: options.notification_arns,
            rollback_configuration: options.rollback_configuration)
        rescue RubyCdk::PreconditionError => e
          raise unless /No updates are to be performed\./.match?(e.message)

          # The race the CDK's direct deployment also catches: the stack took
          # its new state from another deploy while this one was reading it.
          output.announce("#{name}: CloudFormation reports that the update would change nothing. Nothing was applied.")
          return [ hotswap_result(name, info, :no_changes, mode),
            HotswapFacts.new(mode: mode, fell_back: false, swapped: [], non_hotswappable: []) ]
        end
        plan.swapped.each { |function| output.announce("   ✨ #{Hotswap.resource_text(function)} hotswapped!") }

        final_state, final_info, events, problem = follow_operation(target, name)
        if final_state == :stable && (final_info.nil? || DEPLOYED_STATUSES.include?(final_info.status))
          deliver_outputs(final_info, options, name)
          return [ hotswap_result(name, final_info, :deployed, mode, swapped: plan.swapped,
            stack_id: final_info&.id || target, outputs: outputs_of(final_info)),
            HotswapFacts.new(mode: mode, fell_back: false, swapped: plan.swapped, non_hotswappable: []) ]
        end

        output.failure(operation_failure(name, final_state, final_info, events, :deploy, problem))
        [ hotswap_result(name, final_info, :failed, mode, swapped: plan.swapped,
          stack_id: final_state == :absent ? nil : (final_info&.id || target), exit_code: 5),
          HotswapFacts.new(mode: mode, fell_back: false, swapped: plan.swapped, non_hotswappable: []) ]
      end

      # The deployed template against the new one, classified. A template that
      # cannot be read or compared stops the fast path here; the answer is nil
      # then, and the deploy falls back or stops.
      def evaluated_plan(target, name, template)
        deployed = client.get_template(target)
        Hotswap.plan(Diff.of(deployed, template, stack_name: name))
      rescue StandardError
        nil
      end

      # The rejected changes, as the CDK lists them (hotswap-deployments.ts,
      # logRejectedChanges and nonHotswappableChangeMessage): a heading that
      # names the way out, then one line per change. An output has its own
      # shape; the rejected properties are named in the reason itself.
      def report_rejected(plan, mode)
        heading = if mode == Hotswap::FALL_BACK
          "⚠️ The following non-hotswappable changes were found:"
        else
          "⚠️ The following non-hotswappable changes were found. To reconcile these using CloudFormation, " \
            "specify --hotswap-fallback"
        end
        output.announce(heading)
        plan.rejected.each do |change|
          output.announce(if change.resource_type == "Output"
            "    output: #{change.logical_id}, reason: #{change.reason}"
          else
            "    resource: #{change.logical_id}, type: #{change.resource_type}, reason: #{change.reason}"
          end)
        end
      end

      # A hotswap deploy's result, with its facts. The lists are what the
      # result stands for: what was applied and what was refused, not the
      # whole plan. info is the stack's last read: its ID is the best name the
      # stack has.
      def hotswap_result(name, info, outcome, mode, swapped: [], non_hotswappable: [], stack_id: nil, outputs: {}, exit_code: 0)
        DeployResult.new(stack_name: name, stack_id: stack_id || info&.id, outcome: outcome, outputs: outputs,
          exit_code: exit_code, hotswap: HotswapFacts.new(mode: mode, fell_back: false, swapped: swapped,
            non_hotswappable: non_hotswappable))
      end

      # Rebuilds a result of the change-set path with the facts of the hotswap
      # that handed the deploy over to it.
      def with_hotswap_facts(result, facts)
        DeployResult.new(stack_name: result.stack_name, stack_id: result.stack_id, outcome: result.outcome,
          changes: result.changes, outputs: result.outputs, exit_code: result.exit_code, hotswap: facts)
      end

      # A deploy without --hotswap carries no facts; the skip result of one
      # that does carries the empty ones.
      def hotswap_guarded(options, result, facts)
        return result unless options.hotswap || options.hotswap_fallback

        with_hotswap_facts(result, facts)
      end

      # The CDK's HotswapMode word for the flags given.
      def hotswap_mode(options)
        options.hotswap_fallback ? Hotswap::FALL_BACK : Hotswap::HOTSWAP_ONLY
      end

      # The change-set deploy: everything after the skip rule and the hotswap
      # attempt, with what both computed.
      def change_set_deploy(stack, name, state, info, template, parameters, tags, capabilities, on_failure, identity, options)
        # A template too large for a request is placed in the bucket, and the
        # change set carries its URL instead of its body. It is placed here, once
        # a change set is actually coming: a deploy that has nothing to do never
        # reaches this line, so the bytes are not uploaded for it.
        template_url = place_template(stack, template)
        creating = %i[absent review].include?(state)
        output.announce("#{name}: #{creating ? "creating" : "updating"}: preparing a CloudFormation change set...")
        unless state == :absent
          # The name of a change set is unique per stack while it exists, so the
          # one deleted here is waited for, as the CDK waits for it ("deleting
          # may take a bit"): taking the name too early is an AlreadyExists error.
          client.delete_change_set(name, CHANGE_SET_NAME)
          wait_for_change_set_gone(name, CHANGE_SET_NAME)
        end

        change_set = change_set_with_rejection(name, nil, creating) do
          client.create_change_set(name, CHANGE_SET_NAME, template: template_url ? nil : template,
            change_set_type: creating ? :create : :update, parameters: parameters.api, tags: tags, capabilities: capabilities,
            on_stack_failure: creating ? on_failure : nil, template_url: template_url, notification_arns: options.notification_arns,
            rollback_configuration: options.rollback_configuration,
            import_existing_resources: options.import_existing_resources)
        end

        run_change_set(name, change_set, creating, info, stack, capabilities, options, "deploy",
          "Deploy these changes to stack #{name} in account #{identity.account} (#{identity.region})?",
          before_approval: method(:refuse_replacement))
      end

      # From a created change set to the operation's end, the one walk the
      # change-set deploy and an import share: wait for it to be created, the
      # nothing-to-do answer, the rejected set, the change view, the approval,
      # the execution, and the operation followed to a terminal status.
      # before_approval, when given, stands between the change view and the
      # question, where the deploy refuses --no-rollback over a replacement.
      def run_change_set(name, change_set, creating, info, stack, capabilities, options, verb, question, before_approval: nil)
        change_set = wait_for_change_set(name, change_set.id)

        # The stack exists from here on, with an ID of its own. Later calls use
        # the ID, which still names the stack when it has been deleted.
        current = info || client.stack_info(name)
        target = current&.id || name
        wanted_protection = !!stack.termination_protection

        if no_changes?(change_set)
          # An empty change set is left for the console under --no-execute and
          # deleted otherwise, as the CDK leaves and deletes it
          # (deploy-stack.ts, changeSetHasNoChanges).
          if options.no_execute
            output.announce("#{name}: CloudFormation reports that the change set would change nothing. " \
              "It was left unexecuted (--no-execute), and the console can delete it.")
          else
            client.delete_change_set(name, change_set.id)
            output.announce("#{name}: no changes to deploy. CloudFormation reports that the change set is empty." +
              (options.force ? " --force was given, but the template and the parameters lead to no change." : ""))
          end
          reconcile_protection(target, current&.termination_protection, wanted_protection)
          deliver_outputs(current, options, name)
          return DeployResult.new(stack_name: name, stack_id: current&.id,
            outcome: options.no_execute ? :not_executed : :no_changes, outputs: outputs_of(current))
        end

        changes = changes_of(change_set)

        unless executable?(change_set)
          detail = rejection_detail(name, change_set)
          output.failure(detail)
          raise ChangeSetFailed, "#{detail}#{discard(name, change_set.id, creating, false)}"
        end

        output.changes(changes, capabilities: capabilities)
        reconcile_protection(target, current&.termination_protection, wanted_protection)

        if options.no_execute
          output.announce("#{name}: the change set #{change_set.id} was created and left unexecuted (--no-execute). " \
            "Execute it in the CloudFormation console, or run the command again without --no-execute.")
          return DeployResult.new(stack_name: name, stack_id: current&.id, outcome: :not_executed, changes: changes,
            outputs: outputs_of(current))
        end

        before_approval&.call(name, changes, options, creating)

        unless approved?(options, question)
          refused = verb == "deploy" ? "the changes to" : "the import into"
          raise ApprovalRequired, "Approval for #{refused} stack #{name} was not given, so nothing was #{verb}. " \
            "The change set was deleted#{creating ? ", with the new stack" : ""}." \
            "#{discard(name, change_set.id, creating, creating && wanted_protection)}" \
            "\nRun the command again in a terminal to approve it, or with --yes to #{verb} without asking."
        end

        change_set_with_rejection(name, change_set.id, creating, was_protected: creating && wanted_protection) do
          # A creation carries OnStackFailure instead, and the two cannot go together.
          client.execute_change_set(target, change_set.id, disable_rollback: !creating && options.no_rollback,
            retain_except_on_create: true)
        end

        final_state, final_info, events, problem = follow_operation(target, name)
        if final_state == :stable && (final_info.nil? || DEPLOYED_STATUSES.include?(final_info.status))
          deliver_outputs(final_info, options, name)
          return DeployResult.new(stack_name: name, stack_id: final_info&.id || target, outcome: :deployed, changes: changes,
            outputs: outputs_of(final_info))
        end

        output.failure(operation_failure(name, final_state, final_info, events, :deploy, problem))
        DeployResult.new(stack_name: name, stack_id: final_state == :absent ? nil : (final_info&.id || target),
          outcome: :failed, changes: changes, exit_code: 5)
      end

      # The import the CDK's `cdk import` performs (cdk-toolkit.ts:916-1061
      # and api/resource-import/importer.ts at f7c9dca95f440a076c2abd61b66b984624b8548e):
      # existing resources brought under the stack, through one change set
      # whose type is IMPORT and whose ResourcesToImport name each one,
      # executed and followed like a deploy's.
      #
      # resources is what the caller collected before this ran: an Array of
      # { logical_resource_id:, resource_identifier: }, the identifier
      # properties and values that name each existing physical resource --
      # the CDK's resource map (importer.ts:93). The type of each one is read
      # from the template, as the CDK reads it off the diff
      # (importer.ts:451); a logical id the template does not hold is
      # refused before any request.
      def import(stack:, template:, resources:, identity:, options:, change_set_name: IMPORT_CHANGE_SET_NAME)
        # The CLI passes its --change-set-name option through, nil included;
        # the import holds its own default then, as deploy's does at its call
        # site (cli/import.rb, 2026-12-01: the nil reached create_change_set,
        # and the SDK refused the request for the missing name).
        change_set_name ||= IMPORT_CHANGE_SET_NAME
        name = stack.stack_name
        check_account(name, stack, identity, options)

        body = parse_template(template)
        to_import = resources_to_import(resources, body, name)
        tags = tags_of(stack.tags)
        show_target(identity, options)

        state, info = prepare_stack(name, client.stack_state(name))
        current = info || client.stack_info(name)
        target = current&.id || name

        # The template of an IMPORT change set is the deployed one with the
        # additions in it, never the synthesized one: CloudFormation rejects
        # an import that touches the resources that are not being imported
        # (importer.ts, currentTemplateWithAdditions, 306-324). Each
        # addition carries DeletionPolicy Retain where it has none
        # (importer.ts:522-531): what the import brings in must not be lost
        # if the operation fails.
        merged = merged_template(target, body, to_import)
        merged_text = JSON.generate(merged)
        ensure_template_placeable(merged_text)
        capabilities = Capabilities.for(merged)
        # The import carries no parameter values: the ones the stack was last
        # deployed with go back as UsePreviousValue, the CDK's
        # usePreviousParameters for its import (cdk-toolkit.ts:1017).
        parameters = Parameters.new(merged, {}, deployed: info ? client.stack_parameters(target) : nil)

        template_url = place_template(stack, merged_text)
        output.announce("#{name}: importing resources into stack...")
        unless state == :absent
          client.delete_change_set(name, change_set_name)
          wait_for_change_set_gone(name, change_set_name)
        end

        creating = %i[absent review].include?(state)
        change_set = change_set_with_rejection(name, nil, creating) do
          # OnStackFailure stays out: it is a creation's field, and the CDK
          # sends none on its import either (deploy-stack.ts:633-645). A new
          # stack the import fails on sits in ROLLBACK_COMPLETE, where the
          # next deploy deletes it and starts again (section 9).
          client.create_change_set(name, change_set_name, template: template_url ? nil : merged_text,
            change_set_type: :import, parameters: parameters.api, tags: tags, capabilities: capabilities,
            on_stack_failure: nil, template_url: template_url, notification_arns: options.notification_arns,
            resources_to_import: to_import)
        end

        run_change_set(name, change_set, creating, info, stack, capabilities, options, "import",
          "Import these resources into stack #{name} in account #{identity.account} (#{identity.region})?")
      end

      def destroy(stack:, identity:, options:)
        name = stack.stack_name
        # The account rule holds for a destroy as for a deploy: a stack with an
        # env is destroyed only there (section 13).
        check_account(name, stack, identity, options)
        show_target(identity, options)

        state = client.stack_state(name)
        info = state == :absent ? nil : client.stack_info(name)
        if info.nil?
          output.announce("Stack #{name} does not exist: nothing to destroy.")
          return DeployResult.new(stack_name: name, outcome: :no_changes)
        end
        raise StackBusy, busy_message(name, info.status) if state == :busy

        if info.termination_protection
          raise DestroyRefused, "Stack #{name} has termination protection, so destroy refuses to delete it. Nothing was deleted.\n" \
            "Turn it off first (set termination_protection: false on the stack and deploy, or in the CloudFormation console: " \
            "Stack actions, then Edit termination protection), then run `ruby-cdk destroy #{name}` again."
        end

        target = info.id || name
        output.retained(retained_resources(name, client.get_template(target)))
        unless options.yes == true || output.confirm(name) == true
          raise ApprovalRequired, "The name of stack #{name} was not typed, so nothing was deleted.\n" \
            "Run the command again and type the stack name when asked, or with --yes to destroy without asking."
        end

        client.delete_stack(target)
        final_state, final_info, events, problem = follow_operation(target, name)
        if final_state == :absent
          return DeployResult.new(stack_name: name, stack_id: info.id, outcome: :destroyed)
        end

        output.failure(operation_failure(name, final_state, final_info || info, events, :destroy, problem))
        DeployResult.new(stack_name: name, stack_id: final_info&.id || info.id, outcome: :failed, exit_code: 5)
      end

      private

      attr_reader :client, :store, :output, :poller, :operation_poller, :template_publisher

      # --- section 13: who the credentials are for, and where the stack may go

      # Nothing here falls back: every mismatch is refused before any request.
      def check_account(name, stack, identity, options)
        check_identity(identity, options)

        env = stack.env
        if concrete?(env)
          if identity.account.to_s != env.account.to_s
            raise TargetMismatch, "The credentials are for account #{identity.account}, but stack #{name} has env " \
              "#{env.account}/#{env.region}. A stack with an env deploys only there. Nothing was deployed.\n" \
              "Run the command again with a profile of account #{env.account} (--profile NAME), or change the stack's env."
          end
          if identity.region.to_s != env.region.to_s
            raise TargetMismatch, "The client is for region #{identity.region}, but stack #{name} has env " \
              "#{env.account}/#{env.region}. A stack with an env deploys only there. Nothing was deployed.\n" \
              "Run the command again with --region #{env.region}, or change the stack's env."
          end
          return
        end

        return unless options.yes && options.account.nil?

        raise AccountRequired, "An unattended deploy (--yes) of stack #{name}, which has no env, needs --account: " \
          "nobody is there to see the target. The credentials are for account #{identity.account} in #{identity.region}.\n" \
          "Run the command again with --account #{identity.account} if that is the account you mean, or give the stack an env."
      end

      def check_identity(identity, options)
        if identity.nil? || identity.account.to_s.empty?
          raise AccountUnresolved, "No account could be resolved from the credentials, so there is no target to deploy to. Nothing was changed.\n" \
            "Check the profile and the credentials (--profile NAME), then run the command again."
        end

        return if options.account.nil? || options.account.to_s == identity.account.to_s

        raise AccountMismatch, "--account #{options.account} was given, but the credentials are for account #{identity.account}. Nothing was changed.\n" \
          "Run the command again without --account, or with --account #{identity.account} if that is the account you mean " \
          "and the credentials are the ones that are wrong (--profile NAME)."
      end

      # An env with both an account and a region.
      def concrete?(env)
        !env.nil? && env.respond_to?(:account) && env.respond_to?(:region) && !env.account.to_s.empty? && !env.region.to_s.empty?
      end

      def show_target(identity, options)
        output.target(account: identity.account, region: identity.region, profile: options.profile)
      end

      # --- the template, before any request

      def parse_template(template)
        body = JSON.parse(template)
        raise InvalidTemplate, "The template is not a JSON object, so it cannot be deployed." unless body.is_a?(Hash)

        body
      rescue JSON::ParserError, TypeError
        raise InvalidTemplate, "The template is not valid JSON, so CloudFormation cannot take it. Synthesize the stack again."
      end

      # Above the inline limit the template can only deploy from the bucket, by
      # its URL (architecture §8). Without the publisher that places it there,
      # there is no way in, and the deploy is refused here, before any request.
      def ensure_template_placeable(template)
        return if template.bytesize <= INLINE_TEMPLATE_LIMIT || template_publisher

        raise TemplateTooLarge, "The template is #{template.bytesize} bytes, and CloudFormation takes at most " \
          "#{INLINE_TEMPLATE_LIMIT} bytes in a request, so it cannot be sent in the request itself. Nothing was deployed.\n" \
          "A template of this size is placed in the stack's asset bucket first, and the change set then carries the " \
          "file's address instead of the template. To do that, the deployer has to be built with a template publisher " \
          "that places the template in the bucket and answers its address; the `ruby-cdk deploy` command wires one. " \
          "A template that fits in the request needs no publisher."
      end

      # The address to deploy a template by, or nil when it goes in the request.
      # The engine knows the publisher only as the callable the command line
      # wired; which bucket the template lands in is its business, not this one.
      def place_template(stack, template)
        return nil if template.bytesize <= INLINE_TEMPLATE_LIMIT

        template_publisher.call(stack, template)
      end

      def on_failure_code(value)
        ON_FAILURE[value.to_s.downcase] ||
          raise(RubyCdk::UsageError, "--on-failure must be one of DELETE, ROLLBACK or DO_NOTHING, not #{value.inspect}.")
      end

      # --- the stack's state

      # Refuses the states nothing can be done in, removes a failed creation,
      # and answers [state, stack info] with info nil when the stack is absent.
      def prepare_stack(name, state)
        info = state == :absent ? nil : client.stack_info(name)
        return [ :absent, nil ] unless info

        case state
        when :busy
          raise StackBusy, busy_message(name, info.status)
        when :rollback_failed
          raise StackNeedsRepair, "Stack #{name} is in #{info.status} and has to be repaired before it can be deployed again. " \
            "Nothing was changed. #{States.repair_path(info.status)}"
        when :rollback_complete
          output.announce("#{name}: the stack is in #{info.status}, so its first deploy failed and rolled back. " \
            "Deleting it, then creating it again.")
          client.delete_stack(info.id || name)
          final = wait_settled(info.id || name, "its deletion")
          return [ :absent, nil ] if final == :absent

          status = client.stack_info(info.id || name)&.status
          raise StackNeedsRepair, "Stack #{name} could not be deleted: it is in #{status || final}. Nothing was deployed. " \
            "#{States.repair_path(status)}"
        end

        [ state, info ]
      end

      def busy_message(name, status)
        "Stack #{name} is #{status || "busy"}: an operation is already running on it, and two at once is not possible. " \
          "Nothing was changed.\nWait for it to finish (the CloudFormation console shows it), then run the command again."
      end

      # Sleeps until the stack is no longer busy. Answers the state it settled in.
      def wait_settled(target, what)
        polling(operation_poller, "the stack did not finish #{what}") do
          state = client.stack_state(target)
          state unless state == :busy
        end
      end

      # --- section 9: unchanged means skipped

      # Only a template that parses as JSON, and parameters and tags that match,
      # prove that nothing changed. Anything else deploys, and the change set says so.
      #
      # YAML is not read, on purpose. This engine always sends JSON, so a stack
      # holds a YAML template only when another tool deployed it. How
      # CloudFormation types a YAML value is not something to guess at, and it
      # is the Wave 2 port of the cloudformation-include yaml cases that reads
      # it. Until then such a stack is not skipped: its change set is created,
      # CloudFormation answers that there is nothing to do, and the deploy ends
      # with exit 0 one request later.
      def unchanged?(name, info, body, parameters, tags, options, deployed_parameters)
        return false if options.force || options.no_execute || parameters.resolved_by_cloud_formation?

        deployed = JSON.parse(client.get_template(info.id || name).to_s)
        return false unless deployed == body
        return false if parameters.changes?(deployed_parameters)
        return false unless same_notification_arns?(info, options)
        return false unless same_rollback_configuration?(info, options)

        tag_pairs(client.stack_tags(info.id || name)) == tag_pairs(tags)
      rescue JSON::ParserError, TypeError
        false
      end

      # The stack's notification ARNs against the ones asked for, as sets, as
      # the CDK compares them (deploy-stack.ts:992-994 at
      # f7c9dca95f440a076c2abd61b66b984624b8548e, arrayEquals): a deploy
      # without the flag against a stack that has ARNs is a difference, and
      # the change set is created.
      def same_notification_arns?(info, options)
        deployed = info&.notification_arns || []
        asked = options.notification_arns || []
        deployed.all? { |arn| asked.include?(arn) } && asked.all? { |arn| deployed.include?(arn) }
      end

      # The deployed rollback configuration against the desired one, as the
      # CDK compares them (deploy-stack.ts:1079-1089,
      # rollbackConfigurationEquals): the triggers order-independently, by
      # their ARN and their type, and a monitoring time not given a zero. A
      # deploy that does not manage the configuration is never compared:
      # nil, the option, leaves whatever the stack has alone
      # (deploy-stack.ts:1012-1019).
      def same_rollback_configuration?(info, options)
        desired = options.rollback_configuration
        return true if desired.nil?

        deployed = info&.rollback_configuration
        return false if (deployed&.monitoring_time_in_minutes || 0) != (desired.monitoring_time_in_minutes || 0)

        deployed_triggers = deployed&.triggers || []
        desired_triggers = desired.triggers || []
        return false if deployed_triggers.length != desired_triggers.length

        keys = deployed_triggers.map { |trigger| "#{trigger.arn}|#{trigger.type}" }
        desired_triggers.all? { |arn| keys.include?("#{arn}|#{RollbackTrigger::ALARM}") }
      end

      # --- change sets

      # CloudFormation can refuse a change set when the request is made, or when
      # it is executed. The adapter raises RubyCdk::ChangeSetRejected then; the
      # engine cleans up after a creation and reports it with everything else
      # it rejects. was_protected says whether the new stack was protected.
      def change_set_with_rejection(name, change_set_id, creating, was_protected: false)
        yield
      rescue RubyCdk::ChangeSetRejected => e
        raise ChangeSetFailed, "#{e.message}#{discard(name, change_set_id, creating, was_protected)}"
      end

      def wait_for_change_set(name, change_set_id)
        polling(poller, "CloudFormation did not finish creating the change set for stack #{name}") do
          described = client.describe_change_set(name, change_set_id)
          described unless CREATING_STATUSES.include?(described.status)
        end
      end

      # A change set that is not there raises ChangeSetNotFound -- CloudFormation's
      # answer for one that was never created and for one already deleted, as it
      # answered a real stack on 2026-11-29 -- and is gone; one that answers as
      # deleted, or as failed to delete, is gone too; anything else keeps being
      # asked, until the change-set poller gives up. The class is what is
      # rescued: the first version matched the words "not found", which AWS
      # does not say, and no update through a change set ever passed on a real
      # stack.
      def wait_for_change_set_gone(name, change_set_id)
        polling(poller, "CloudFormation did not finish deleting the earlier change set of stack #{name}") do
          described = begin
            client.describe_change_set(name, change_set_id)
          rescue RubyCdk::ChangeSetNotFound
            :gone
          end
          :gone if described == :gone || %w[DELETE_COMPLETE DELETE_FAILED].include?(described.status)
        end
      end

      def no_changes?(change_set)
        if change_set.status == "CREATE_COMPLETE"
          return changes_of(change_set).empty?
        end

        reason = change_set.status_reason.to_s
        change_set.status == "FAILED" && NO_CHANGE_REASONS.any? { |known| reason.start_with?(known) }
      end

      def executable?(change_set)
        change_set.status == "CREATE_COMPLETE" && [ nil, "AVAILABLE" ].include?(change_set.execution_status)
      end

      def changes_of(change_set)
        change_set.changes || []
      end

      def rejection_detail(name, change_set)
        head = if change_set.status == "FAILED"
          "CloudFormation rejected the change set for stack #{name}: #{change_set.status_reason}"
        else
          "The change set for stack #{name} cannot be executed (#{change_set.status}, " \
            "#{change_set.execution_status || "no execution status"}): #{change_set.status_reason}"
        end
        lines = [ head ]
        operation_events(name, change_set.id).each do |event|
          lines << "  #{event.logical_id} (#{event.resource_type}) #{event.resource_status}: #{event.status_reason}"
        end
        lines << "Correct the cause and run `ruby-cdk deploy #{name}` again."
        lines.join("\n")
      end

      # The early validation events, when the client can read them. When it
      # cannot, the answer is empty and the reason is still reported.
      def operation_events(name, change_set_id)
        return [] unless client.respond_to?(:operation_events)

        Array(client.operation_events(name, change_set_id))
      rescue NotImplementedError, StandardError
        []
      end

      # Housekeeping. A change set that is not going to be executed is deleted,
      # and so is the stack a creation made. was_protected says whether that
      # stack was protected from deletion, which then has to be lifted first.
      # Answers a note when the cleanup did not finish, and nil when it did.
      def discard(name, change_set_id, creating, was_protected)
        client.delete_change_set(name, change_set_id) if change_set_id
        if creating && client.stack_state(name) == :review
          client.update_termination_protection(name, enabled: false) if was_protected
          client.delete_stack(name)
          wait_settled(name, "its deletion")
        end
        nil
      rescue StandardError => e
        "\nThe cleanup after that did not finish (#{e.message}). Look at stack #{name} in the CloudFormation console " \
          "and remove what is left of it before deploying it again."
      end

      # A change set that replaces a resource is not executed with rollback
      # disabled, as the CDK refuses it (deploy-stack.ts,
      # checkAndExecuteChangeSet): the point of --no-rollback is to keep what a
      # failed operation has provisioned, and a resource that is being replaced
      # is not kept. Nothing is executed, and the way in is to drop the flag.
      def refuse_replacement(name, changes, options, creating)
        return if creating || !options.no_rollback

        replacing = changes.reject { |change| change.replacement.nil? || change.replacement == "False" }
        return if replacing.empty?

        names = replacing.map(&:logical_id).join(", ")
        raise ReplacementNeedsRollback, "Stack #{name}: --no-rollback was given, and the change set replaces #{names}. " \
          "A resource that is replaced cannot be recovered when the update fails, because with rollback disabled " \
          "there is nothing to restore it from. Nothing was executed.\n" \
          "Run `ruby-cdk deploy #{name}` again without --no-rollback to deploy this change with rollback, " \
          "or with --no-execute to create the change set and read what replaces what first."
      end

      # The request's ResourcesToImport from the resources the caller
      # collected: the type of each one read from the template, the CDK's
      # makeResourcesToImport (importer.ts:448-454). A logical id the
      # template does not hold is refused before any request: there is
      # nothing in the stack's definition to import it as.
      def resources_to_import(resources, body, name)
        declared = body["Resources"].is_a?(Hash) ? body["Resources"] : {}
        resources.map do |resource|
          logical_id = resource[:logical_resource_id] || resource["logical_resource_id"]
          identifier = resource[:resource_identifier] || resource["resource_identifier"]
          definition = declared[logical_id]
          unless definition
            raise ImportableMissing, "The template of stack #{name} has no resource #{logical_id.inspect}, so there is nothing to " \
              "import it as. Nothing was imported.\n" \
              "Run `ruby-cdk diff #{name}` to see what the app defines, then build the import from its resources."
          end

          ResourceToImport.new(logical_resource_id: logical_id, resource_type: definition["Type"],
            resource_identifier: (identifier || {}).to_h { |key, value| [ key.to_s, value.to_s ] })
        end
      end

      # The deployed template with the additions in it. A copy, read fresh:
      # neither the synthesized body this was built from nor the deployed
      # text CloudFormation holds is mutated by it, which is what the CDK's
      # structuredClone guards (its issue 1575).
      def merged_template(target, body, to_import)
        deployed = client.get_template(target)
        merged = deployed.nil? || deployed.to_s.strip.empty? ? {} : JSON.parse(deployed.to_s)
        unless merged.is_a?(Hash)
          raise InvalidTemplate, "The deployed template of stack #{target} is not a JSON object, so it cannot be the template of an import."
        end

        merged["Resources"] = {} unless merged["Resources"].is_a?(Hash)
        to_import.each do |resource|
          definition = body["Resources"][resource.logical_resource_id]
          definition["DeletionPolicy"] ||= "Retain"
          merged["Resources"][resource.logical_resource_id] = definition
        end
        merged
      rescue JSON::ParserError, TypeError
        raise InvalidTemplate, "The deployed template of stack #{target} is not valid JSON, so it cannot be the template of an import."
      end

      def reconcile_protection(target, current, wanted)
        # A wish that is not set counts as false, so a stack that stops asking
        # loses the protection on the next deploy. The CDK reconciles the same
        # way (deploy-stack.ts, updateTerminationProtection:
        # `terminationProtection ?? false`).
        wanted = !!wanted
        return if !!current == wanted

        client.update_termination_protection(target, enabled: wanted)
      end

      # Whether a deploy may go ahead without a person: --yes, or a yes to the
      # question. Both have to be exactly true: anything else an output answers
      # is not an approval, and an approval given by accident is the worst thing
      # this engine can do.
      def approved?(options, question)
        options.yes == true || output.ask(question) == true
      end

      # --- an operation in progress

      # Follows the operation from its start to a terminal status, printing
      # every event as it arrives. Answers [state, stack info, events, problem]:
      # the info is nil when the stack is gone, and problem carries the error
      # when the status could not be placed.
      def follow_operation(target, name)
        seen = {}
        events = []
        stale_reviews = 0
        @events_unavailable = false
        @newest_event = nil

        settled = polling(operation_poller, "the operation on stack #{name} did not finish") do
          read_events(target, seen, events, name)
          current = begin
            client.stack_state(target)
          rescue RubyCdk::PreconditionError => e
            # A status this tool cannot place ends the wait as an operation
            # failure (exit 5) instead of escaping as exit 1: the operation that
            # was under way is what to report. Anything else, a throttling blip
            # among them, keeps being retried.
            raise unless /does not know how to place/.match?(e.message)

            [ :unreadable, e ]
          end
          case current
          when Array then current
          when :busy
            stale_reviews = 0
            nil
          when :review
            # Right after an execution the status from before it can still be read.
            stale_reviews += 1
            stale_reviews <= STALE_REVIEW_READS ? nil : [ current, nil ]
          else
            [ current, nil ]
          end
        end
        state = settled.first
        problem = settled.last
        read_events(target, seen, events, name)

        info = nil
        if state != :absent && state != :unreadable
          begin
            info = client.stack_info(target)
          rescue StandardError => e
            # DescribeStacks blipped after the status had settled: the deploy
            # still stands, and only its outputs are missing.
            output.announce("The final state of stack #{name} could not be described (#{e.message}); " \
              "its status had already settled as #{state}, and the outputs could not be read.")
          end
        end
        [ state, info, events, problem ]
      end

      # Prints the events that have not been read yet. The first read leaves the
      # moment to the client; the next ones ask for what is newer than the last
      # event read, which is kept between the reads of one operation.
      def read_events(target, seen, events, name)
        return if @events_unavailable

        client.events(target, after: @newest_event).sort_by { |event| event.timestamp || Time.at(0) }.each do |event|
          next if seen[event]

          seen[event] = true
          events << event
          output.event(event)
          timestamp = event.timestamp
          @newest_event = timestamp if timestamp && (@newest_event.nil? || timestamp > @newest_event)
        end
      rescue StandardError => e
        @events_unavailable = true
        output.announce("The events of stack #{name} could not be read (#{e.message}), so they are not shown. " \
          "The stack's status is still followed.")
      end

      # Why an operation this engine started did not end well, with the
      # resources that failed and the command to run next. purpose is :deploy
      # or :destroy. problem is the error that stopped the wait, when there was
      # one.
      def operation_failure(name, state, info, events, purpose, problem = nil)
        lines = [ failure_head(name, state, info&.status, purpose, problem) ]
        failed = failed_resources(events)
        if failed.any?
          lines << "Resources that failed:"
          failed.each { |logical_id, (resource_type, resource_status, reason)| lines << "  #{logical_id} (#{resource_type}) #{resource_status}: #{reason}" }
        else
          lines << "No resource reported a failure in the events that were read. Read the stack's events in the CloudFormation console."
        end
        lines.join("\n")
      end

      # The first lines of a failure: what happened and what to do next.
      def failure_head(name, state, status, purpose, problem = nil)
        if state == :unreadable
          return "The status of stack #{name} could not be placed or read while the operation was under way " \
            "(#{problem&.message || "CloudFormation stopped answering"}). The operation went on in AWS.\n" \
            "Look at the stack in the CloudFormation console, then run the command again."
        end

        if purpose == :destroy
          if state == :review
            return "Stack #{name} is still in REVIEW_IN_PROGRESS: the deletion did not start.\n" \
              "Look at the stack in the CloudFormation console, then run the command again."
          end

          way_out = States.repair_path(status) ||
            "Look at the stack in the CloudFormation console, fix what blocks the deletion, and run `ruby-cdk destroy #{name}` again."
          return "Stack #{name} could not be deleted: it ended in #{status}.\n#{way_out}"
        end

        case state
        when :absent
          "Stack #{name} is gone: its creation failed, and CloudFormation deleted it as its change set asked.\n" \
            "Fix the cause and run `ruby-cdk deploy #{name}` again."
        when :review
          "Stack #{name} is still in REVIEW_IN_PROGRESS: the execution of its change set did not start.\n" \
            "Look at the stack in the CloudFormation console, then run the command again."
        else
          failed_status(name, status)
        end
      end

      # For a deploy that ended in a status that is not a stable one.
      def failed_status(name, status)
        head, next_step =
          if (repair = States.repair_path(status))
            [ "Stack #{name} ended in #{status}, and has to be repaired before it can be deployed again.", repair ]
          elsif FAILED_CREATION_STATUSES.include?(status)
            [ "Stack #{name} ended in #{status}: its creation failed and was rolled back.",
              "Fix the cause and run `ruby-cdk deploy #{name}` again: the failed stack is deleted and created again." ]
          else
            [ "Stack #{name} ended in #{status}: the operation was rolled back.", "Fix the cause and run `ruby-cdk deploy #{name}` again." ]
          end
        "#{head}\n#{next_step}"
      end

      # { logical id => [ resource type, status, reason ] }, from the last
      # failure of each resource. The stack's own events are left out: they
      # summarise the resources.
      def failed_resources(events)
        events.select { |event| event.resource_status.to_s.end_with?("_FAILED") && event.resource_type != STACK_TYPE }
          .group_by(&:logical_id)
          .transform_values { |list| last = list.last; [ last.resource_type, last.resource_status, last.status_reason ] }
      end

      def polling(waiter, description)
        waiter.run { yield }
      rescue WaitTimedOut
        raise WaitTimedOut, "Stopped waiting: #{description} within the limit of #{waiter.limit} seconds. " \
          "Nothing was changed by stopping; the operation goes on in AWS.\n" \
          "Look at the stack in the CloudFormation console and run the command again once it has finished."
      end

      # --- outputs

      def outputs_of(info)
        info&.outputs || {}
      end

      # The file holds every stack of the command, as { stack name => outputs },
      # which is how the CDK accumulates it (cdk-toolkit.ts): what was written
      # for another stack stays, and a deploy with nothing to say leaves the
      # file alone but for its own entry.
      def deliver_outputs(info, options, name)
        outputs = outputs_of(info)
        output.outputs(outputs)
        return unless options.outputs_file

        written = begin
          JSON.parse(File.read(options.outputs_file))
        rescue StandardError
          {}
        end
        File.write(options.outputs_file, "#{JSON.pretty_generate(written.merge(name => outputs))}\n")
      rescue StandardError => e
        # The deploy stood; a file that cannot be written must not undo it.
        output.announce("The deploy succeeded, but the outputs could not be written to " \
          "#{options.outputs_file} (#{e.message}). They were printed above.")
      end

      # --- tags

      # The stack's own tags, with the command's on top of them.
      def tags_of(*sources)
        merged = {}
        sources.each do |source|
          entries_of(source).each { |key, value| merged[key.to_s] = value.to_s }
        end
        merged.map { |key, value| { key: key, value: value } }
      end

      def tag_pairs(tags)
        entries_of(tags).map { |key, value| [ key.to_s, value.to_s ] }.sort
      end

      # [key, value] pairs from a Hash, from { key:, value: } hashes, or from pairs.
      def entries_of(tags)
        case tags
        when Hash then tags.to_a
        when Array
          tags.map do |tag|
            if tag.is_a?(Hash)
              [ tag[:key] || tag["key"], tag[:value] || tag["value"] ]
            else
              Array(tag)
            end
          end
        else []
        end
      end

      # --- destroy

      # The resources the stack's template keeps when the stack is deleted.
      def retained_resources(name, template_text)
        body = JSON.parse(template_text.to_s)
        resources = body.is_a?(Hash) && body["Resources"].is_a?(Hash) ? body["Resources"] : {}
        resources.filter_map do |logical_id, resource|
          policy = resource.is_a?(Hash) ? resource["DeletionPolicy"] : nil
          next unless RETAINING_POLICIES.include?(policy)

          RetainedResource.new(logical_id: logical_id, resource_type: resource["Type"], deletion_policy: policy)
        end.sort_by(&:logical_id)
      rescue JSON::ParserError, TypeError
        output.announce("The deployed template of stack #{name} is not JSON this tool can read, so the resources it retains " \
          "could not be listed. Read its DeletionPolicy values in the CloudFormation console before confirming.")
        []
      end
    end
  end
end
