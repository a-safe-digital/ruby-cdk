# frozen_string_literal: true

require_relative "../deploy"
require_relative "states"

module RubyCdk
  module Deploy
    # In-memory stand-ins for the two ports and the output, for tests. Nothing
    # here reaches AWS, and nothing here needs a credential.
    #
    # The CloudFormation fake works the way the CDK's own tests do: answers are
    # scripted per operation and consumed in order, and every call the engine
    # made is kept for the assertions. Underneath that it keeps a small state,
    # so a test that needs nothing special writes almost nothing:
    #
    # - a stack registered with a status answers stack_state, stack_info,
    #   get_template, stack_parameters and stack_tags from it;
    # - creating a change set brings a new stack into REVIEW_IN_PROGRESS;
    # - executing a change set ends in the status the test chose
    #   (execute_result), CREATE_COMPLETE, IMPORT_COMPLETE or UPDATE_COMPLETE
    #   by the kind of it; an import's resources join the stack's own;
    # - deleting a stack ends in DELETE_COMPLETE.
    #
    #   client = Fakes::CfnClient.new
    #   client.stack("blog", status: "ROLLBACK_COMPLETE")
    #   client.on(:describe_change_set, ChangeSet.new(status: "FAILED", status_reason: "wrong type"))
    #   out = Fakes::Output.new(approvals: false)
    #   error = assert_raises(RubyCdk::Deploy::ChangeSetFailed) do
    #     Deployer.new(client: client, store: Fakes::ObjectStore.new, output: out, poller: Poller.instant,
    #       operation_poller: Poller.instant).deploy(stack:, template:, identity: client.identity,
    #       options: DeployOptions.new(account: Fakes::CfnClient::ACCOUNT))
    #   end
    #   assert_equal %i[stack_state stack_info delete_stack stack_state create_change_set describe_change_set stack_info
    #                   operation_events delete_change_set stack_state delete_stack stack_state],
    #     client.operations
    module Fakes
      # One call the engine made: the operation, its positional arguments and its keywords.
      Call = Struct.new(:operation, :args, :kwargs, keyword_init: true)

      # A stack as the fake keeps it.
      Record = Struct.new(:name, :id, :status, :template, :parameters, :tags, :outputs, :termination_protection, :events,
        :resources, :notification_arns, :rollback_configuration, keyword_init: true)

      # A change set as the fake keeps it. empty marks one CloudFormation would
      # refuse: created for a stack whose template is already the new one.
      ChangeSetRecord = Struct.new(:id, :type, :template, :template_url, :parameters, :tags, :capabilities, :on_stack_failure,
        :notification_arns, :rollback_configuration, :import_existing_resources, :resources_to_import, :empty, keyword_init: true)

      # The CloudFormation port, scripted.
      class CfnClient
        include RubyCdk::Deploy::CfnClient

        ACCOUNT = "111122223333"
        REGION = "eu-west-1"
        STACK_TYPE = "AWS::CloudFormation::Stack"

        # The identifier property sets of the resource types the import cases
        # bring, as CloudFormation answers GetTemplateSummary's
        # ResourceIdentifierSummaries for them.
        IDENTIFIER_SETS = {
          "AWS::S3::Bucket" => [ [ "BucketName" ] ],
          "AWS::SQS::Queue" => [ [ "QueueName" ] ],
          "AWS::DynamoDB::Table" => [ [ "TableName" ] ],
          "AWS::DynamoDB::GlobalTable" => [ [ "TableName" ], [ "TableArn" ], [ "TableStreamArn" ] ],
          "AWS::Route53::KeySigningKey" => [ [ "HostedZoneId", "Name" ] ]
        }.freeze

        attr_reader :calls, :executions, :identity
        # { change set id => ChangeSetRecord }, in the order they were created.
        attr_reader :change_sets

        # identity is what resolve_identity answers unless it is scripted.
        def initialize(identity: Identity.new(account: ACCOUNT, region: REGION, arn: "arn:aws:iam::#{ACCOUNT}:user/deployer"))
          @identity = identity
          @stacks = {}
          @scripts = Hash.new { |hash, operation| hash[operation] = [] }
          @calls = []
          @change_sets = {}
          @executions = []
          @drifts = {}
          @drifts_by_detection_id = {}
          @tick = 0
          @execute_result = nil
        end

        # --- scripting

        # The next answers of an operation, in order. An answer is a value,
        # which is returned; an Exception, which is raised; or a callable, which
        # is called with the Call and answers what it returns. The last answer
        # repeats, which is what a poll needs.
        def on(operation, *answers)
          @scripts[operation].concat(answers)
          self
        end

        # Registers a stack as CloudFormation describes it. Registering a name
        # again keeps its ID and its events.
        def stack(name, status: "CREATE_COMPLETE", template: nil, parameters: {}, tags: [], outputs: {}, termination_protection: false,
          resources: [], notification_arns: [], rollback_configuration: nil, id: nil)
          old = lookup(name)
          @stacks[name] = Record.new(
            name: name, id: id || old&.id || "arn:aws:cloudformation:#{REGION}:#{ACCOUNT}:stack/#{name}/id-#{next_number}",
            status: status, template: template, parameters: parameters, tags: tags, outputs: outputs,
            termination_protection: termination_protection, events: old&.events || [], resources: resources,
            notification_arns: notification_arns, rollback_configuration: kept_rollback_configuration(rollback_configuration)
          )
          self
        end

        # Adds an event to a stack's history, after the ones already there.
        # at is a Time; by default each event is a second later than the last.
        def emit(name, resource_status, logical_id: name, resource_type: STACK_TYPE, status_reason: nil, at: nil)
          stack(name, status: "CREATE_IN_PROGRESS") unless lookup(name)
          lookup(name).events << Event.new(
            resource_status: resource_status, logical_id: logical_id, resource_type: resource_type,
            status_reason: status_reason, timestamp: at || later
          )
          self
        end

        # The status a stack ends in when its change set is executed. nil is the
        # default: CREATE_COMPLETE for a creation, UPDATE_COMPLETE for an update.
        def execute_result(status)
          @execute_result = status
          self
        end

        # Registers a stack's drift answers. detection_id is what
        # detect_stack_drift answers; statuses are what
        # describe_stack_drift_detection_status answers, consumed in order with
        # the last repeating, which is what a poll needs -- hashes of the fields
        # of DriftDetectionStatus; resources are what
        # describe_stack_resource_drifts answers, hashes of the fields of
        # ResourceDrift. A stack registered without one gets the defaults: an
        # ID of its own, a completed detection, no drift.
        def drift(name, detection_id: "drift-detection-#{next_number}",
          statuses: [ { detection_status: "DETECTION_COMPLETE" } ], resources: [])
          stack(name) unless lookup(name)
          record_drift(name, detection_id, statuses, resources)
          self
        end

        # --- what the engine did

        # The operations, in the order they were called.
        def operations
          calls.map(&:operation)
        end

        def calls_to(operation)
          calls.select { |call| call.operation == operation }
        end

        # The keywords of each call of an operation.
        def kwargs_of(operation)
          calls_to(operation).map(&:kwargs)
        end

        def last(operation)
          calls_to(operation).last
        end

        def stack_record(name)
          lookup(name)
        end

        # --- the port

        def resolve_identity
          scripted(:resolve_identity) { @identity }
        end

        def stack_state(name)
          scripted(:stack_state, name) do
            record = lookup(name)
            record ? States.classify(record.status) : :absent
          end
        end

        def stack_info(name)
          scripted(:stack_info, name) do
            record = lookup(name)
            record && info_of(record)
          end
        end

        def stack_parameters(name)
          scripted(:stack_parameters, name) { lookup(name)&.parameters || {} }
        end

        def stack_tags(name)
          scripted(:stack_tags, name) { lookup(name)&.tags || [] }
        end

        def create_change_set(name, change_set_name, template:, change_set_type:, parameters:, tags:, capabilities:,
          on_stack_failure: nil, template_url: nil, notification_arns: nil, rollback_configuration: nil,
          import_existing_resources: false, resources_to_import: nil)
          scripted(:create_change_set, name, change_set_name, template: template, change_set_type: change_set_type,
            parameters: parameters, tags: tags, capabilities: capabilities, on_stack_failure: on_stack_failure,
            template_url: template_url, notification_arns: notification_arns, rollback_configuration: rollback_configuration,
            import_existing_resources: import_existing_resources, resources_to_import: resources_to_import) do
            id = "arn:aws:cloudformation:#{REGION}:#{ACCOUNT}:changeSet/#{change_set_name}/#{next_number}"
            record = lookup(name)
            # CloudFormation refuses a change set that would change nothing: the
            # set is created FAILED, with the reason (the CDK's own fake marks
            # it the same way, fake-cloudformation.ts). Nothing changes only
            # when the template, the parameters and the tags are all the same.
            # A template placed in the bucket cannot be compared here, so its
            # change set is never marked empty. A test that wants another
            # answer scripts it.
            new_parameters = pairs_of(parameters, record)
            unchanged = template_url.nil? && change_set_type == :update && record && record.template == template &&
              new_parameters == (record.parameters || {}) && tags == (record.tags || []) &&
              same_notification_arns?(record, notification_arns)
            @change_sets[id] = ChangeSetRecord.new(id: id, type: change_set_type, template: template, template_url: template_url,
              parameters: new_parameters, tags: tags, capabilities: capabilities, on_stack_failure: on_stack_failure,
              notification_arns: notification_arns, rollback_configuration: rollback_configuration,
              import_existing_resources: import_existing_resources, resources_to_import: resources_to_import, empty: unchanged)
            # A change set brings a stack into existence only when there is
            # none: a CREATE change set always, an IMPORT change set for a
            # stack that does not exist yet, never one on a stack it would
            # import into.
            bring_into_review(name, template, parameters, tags, notification_arns) if change_set_type == :create ||
              (change_set_type == :import && (record.nil? || record.status == StackStatus::DELETED))
            ChangeSet.new(id: id)
          end
        end

        # The identifier property sets of the types the template uses: the
        # table below, or a scripted answer. The table carries the types the
        # tests import; CloudFormation knows every type it takes.
        def resource_identifier_summaries(template)
          scripted(:resource_identifier_summaries, template) do
            IDENTIFIER_SETS.map do |type, sets|
              ResourceIdentifierSummary.new(type: type, identifier_sets: sets)
            end
          end
        end

        # The direct update of --hotswap. CloudFormation refuses an update that
        # would change nothing (the CDK's direct deployment matches the words
        # of the refusal), so the fake refuses one whose template and
        # parameters and tags are already the stack's. A test that wants
        # another answer scripts it.
        def update_stack(name, template:, parameters:, tags:, capabilities:, template_url: nil, notification_arns: nil,
          rollback_configuration: nil)
          scripted(:update_stack, name, template: template, template_url: template_url, parameters: parameters,
            tags: tags, capabilities: capabilities, notification_arns: notification_arns,
            rollback_configuration: rollback_configuration) do
            record = lookup(name)
            new_parameters = pairs_of(parameters, record)
            if template_url.nil? && record && record.template == template &&
              new_parameters == (record.parameters || {}) && tags == (record.tags || [])
              raise RubyCdk::PreconditionError, "ValidationError: No updates are to be performed."
            end

            record.template = template if template
            record.parameters = new_parameters
            record.tags = tags
            record.notification_arns = notification_arns || record.notification_arns
            record.rollback_configuration = kept_rollback_configuration(rollback_configuration) || record.rollback_configuration
            record.status = "UPDATE_COMPLETE"
            nil
          end
        end

        def describe_change_set(name, change_set_id)
          scripted(:describe_change_set, name, change_set_id) do
            change_set = @change_sets[change_set_id]
            if change_set.nil?
              # A change set that is not there is an error, as it is to
              # CloudFormation: never created or already deleted, it answers
              # ChangeSetNotFound (read on a real stack on 2026-11-29). The
              # first version of this fake answered a DELETE_COMPLETE status
              # instead, and the engine matched the words "not found": every
              # test was green while every update through a change set failed
              # on a real stack.
              raise RubyCdk::ChangeSetNotFound, "ChangeSetNotFound: ChangeSet [#{change_set_id}] does not exist"
            elsif change_set.empty
              ChangeSet.new(id: change_set_id, status: "FAILED",
                status_reason: "The submitted information didn't contain changes.", changes: [])
            elsif change_set.type == :import
              # An import's changes are its imports, as CloudFormation
              # describes them: one Import action per resource, its logical
              # id and its type.
              ChangeSet.new(id: change_set_id, status: "CREATE_COMPLETE", execution_status: "AVAILABLE",
                changes: (change_set.resources_to_import || []).map do |import|
                  Change.new(action: "Import", logical_id: import.logical_resource_id, resource_type: import.resource_type,
                    replacement: nil, detail: nil)
                end)
            else
              ChangeSet.new(id: change_set_id, status: "CREATE_COMPLETE", execution_status: "AVAILABLE",
                changes: [ Change.new(action: change_set.type == :update ? "Modify" : "Add", logical_id: "Bucket",
                  resource_type: "AWS::S3::Bucket", replacement: "False", detail: nil) ])
            end
          end
        end

        def execute_change_set(name, change_set_id, disable_rollback: false, retain_except_on_create: true)
          scripted(:execute_change_set, name, change_set_id, disable_rollback: disable_rollback,
            retain_except_on_create: retain_except_on_create) do
            @executions << { name: name, change_set_id: change_set_id, disable_rollback: disable_rollback,
              retain_except_on_create: retain_except_on_create }
            change_set = @change_sets[change_set_id]
            record = lookup(name)
            if change_set && record
              record.template = change_set.template
              record.parameters = change_set.parameters
              record.tags = change_set.tags
              record.notification_arns = change_set.notification_arns || record.notification_arns
              record.rollback_configuration = kept_rollback_configuration(change_set.rollback_configuration) || record.rollback_configuration
              record.status = @execute_result || default_result_of(change_set)
              Array(change_set.resources_to_import).each do |import|
                adopt(record, import)
              end
            end
          end
        end

        def delete_change_set(name, change_set_id)
          scripted(:delete_change_set, name, change_set_id) { @change_sets.delete(change_set_id) }
        end

        # A stack protected from deletion is not deleted, as in CloudFormation.
        def delete_stack(name)
          scripted(:delete_stack, name) do
            record = lookup(name)
            if record
              refuse_protected(record)
              record.status = "DELETE_COMPLETE"
            end
          end
        end

        def list_resources(name_or_id)
          scripted(:list_resources, name_or_id) { lookup(name_or_id)&.resources || [] }
        end

        # Every registered stack that is not deleted.
        def list_stacks
          scripted(:list_stacks) do
            @stacks.values.reject { |record| record.status == StackStatus::DELETED }
              .map { |record| ListedStack.new(name: record.name, id: record.id, status: record.status) }
          end
        end

        def events(name_or_id, after:)
          scripted(:events, name_or_id, after: after) do
            (lookup(name_or_id)&.events || []).select { |event| after.nil? || event.timestamp > after }
          end
        end

        def get_template(name)
          scripted(:get_template, name) { lookup(name)&.template }
        end

        def update_termination_protection(name, enabled:)
          scripted(:update_termination_protection, name, enabled: enabled) do
            record = lookup(name)
            record.termination_protection = enabled if record
          end
        end

        # CloudFormation's own events are only ever scripted here.
        def operation_events(name, change_set_id)
          scripted(:operation_events, name, change_set_id) { [] }
        end

        def detect_stack_drift(name_or_id)
          scripted(:detect_stack_drift, name_or_id) do
            record = lookup(name_or_id)
            unless record
              raise RubyCdk::PreconditionError, "ValidationError: Stack #{name_or_id} does not exist"
            end

            drift_entry(record).fetch(:detection_id)
          end
        end

        def describe_stack_drift_detection_status(detection_id)
          scripted(:describe_stack_drift_detection_status, detection_id) do
            entry = @drifts_by_detection_id[detection_id]
            unless entry
              raise RubyCdk::PreconditionError, "ValidationError: There is no drift detection #{detection_id}"
            end

            answers = entry[:statuses]
            answer = answers[entry[:taken]] || answers.last
            entry[:taken] += 1
            answer.is_a?(Hash) ? DriftDetectionStatus.new(**answer) : answer
          end
        end

        def describe_stack_resource_drifts(name_or_id)
          scripted(:describe_stack_resource_drifts, name_or_id) do
            record = lookup(name_or_id)
            unless record
              raise RubyCdk::PreconditionError, "ValidationError: Stack #{name_or_id} does not exist"
            end

            entry = drift_entry(record)
            return nil if entry[:resources].nil?

            entry[:resources].map { |resource| resource_drift_of(resource) }
          end
        end

        private

        # Records the call, answers from the script when there is one, and
        # otherwise leaves it to the block.
        def scripted(operation, *args, **kwargs)
          @calls << Call.new(operation: operation, args: args, kwargs: kwargs)
          queue = @scripts[operation]
          unless queue.empty?
            answer = queue.length > 1 ? queue.shift : queue.first
            raise answer if answer.is_a?(Exception)
            return answer.call(Call.new(operation: operation, args: args, kwargs: kwargs)) if answer.respond_to?(:call)

            return answer
          end
          yield
        end

        def lookup(name_or_id)
          @stacks.each_value.find { |record| record.name == name_or_id || record.id == name_or_id }
        end

        # The drift entry of a stack's record, made when first asked for.
        def drift_entry(record)
          @drifts[record.name] ||= record_drift(record.name, "drift-detection-#{next_number}",
            [ { detection_status: "DETECTION_COMPLETE" } ], [])
        end

        def record_drift(name, detection_id, statuses, resources)
          entry = { detection_id: detection_id, statuses: statuses, taken: 0, resources: resources }
          @drifts[name] = entry
          @drifts_by_detection_id[detection_id] = entry
        end

        # A drift record as the port describes it: the hash a test wrote, or one
        # already built. A record without a status is in sync, which is the
        # answer a plain detection gives.
        def resource_drift_of(resource)
          return resource if resource.is_a?(ResourceDrift)

          ResourceDrift.new(
            logical_id: resource[:logical_id],
            physical_id: resource[:physical_id],
            resource_type: resource[:resource_type],
            status: resource[:status] || "IN_SYNC",
            status_reason: resource[:status_reason],
            property_differences: (resource[:property_differences] || []).map do |difference|
              difference.is_a?(PropertyDifference) ? difference : PropertyDifference.new(**difference)
            end
          )
        end

        # A CREATE change set is what brings a stack into existence, with nothing
        # in it yet, as in CloudFormation. A stack that does not exist, or was
        # deleted, comes into being with an ID of its own; one that is already
        # waiting in REVIEW_IN_PROGRESS keeps its ID and takes the new template.
        def bring_into_review(name, template, parameters, tags, notification_arns)
          record = lookup(name)
          fresh = record.nil? || record.status == StackStatus::DELETED
          stack(name, status: "REVIEW_IN_PROGRESS", template: template, parameters: pairs_of(parameters, fresh ? nil : record),
            tags: tags, notification_arns: notification_arns || record&.notification_arns || [],
            id: fresh ? "arn:aws:cloudformation:#{REGION}:#{ACCOUNT}:stack/#{name}/id-#{next_number}" : nil,
            outputs: record&.outputs || {}, resources: record&.resources || [])
        end

        def info_of(record)
          StackInfo.new(name: record.name, id: record.id, status: record.status, outputs: record.outputs,
            termination_protection: record.termination_protection, notification_arns: record.notification_arns || [],
            rollback_configuration: record.rollback_configuration)
        end

        # The status a stack ends an execution in, when the test chose none:
        # a creation CREATE_COMPLETE, an import IMPORT_COMPLETE, an update
        # UPDATE_COMPLETE.
        def default_result_of(change_set)
          if change_set.type == :create
            "CREATE_COMPLETE"
          elsif change_set.type == :import
            "IMPORT_COMPLETE"
          else
            "UPDATE_COMPLETE"
          end
        end

        # The resources of an executed import now belong to the stack: one
        # entry each, its physical id the identifier the import named (the
        # values joined when the identifier set is compound).
        def adopt(record, import)
          physical = import.resource_identifier.values.join(",")
          kept = (record.resources || []).reject { |resource| resource.logical_id == import.logical_resource_id }
          record.resources = kept + [ StackResource.new(logical_id: import.logical_resource_id, status: "IMPORT_COMPLETE",
            physical_id: physical) ]
        end

        # The parameters of a change set as the stack keeps them: { key => value }.
        # A use_previous_value entry keeps what the stack has, which is how the
        # masked value of a NoEcho parameter goes back as it came.
        def pairs_of(parameters, record = nil)
          parameters.to_a.map do |pair|
            key = pair[:parameter_key] || pair["parameter_key"]
            if pair[:use_previous_value]
              [ key, record&.parameters&.dig(key) ]
            else
              [ key, pair[:parameter_value] || pair["parameter_value"] ]
            end
          end.to_h
        end

        # Whether the change set's NotificationARNs are the stack's, as sets,
        # the way the CDK's engine compares them before it skips a deploy
        # (deploy-stack.ts, arrayEquals). A difference is a change CloudFormation
        # would carry.
        def same_notification_arns?(record, asked)
          deployed = record&.notification_arns || []
          asked = asked || []
          deployed.all? { |arn| asked.include?(arn) } && asked.all? { |arn| deployed.include?(arn) }
        end

        # A rollback configuration as the stack keeps it: every trigger with
        # its type, the way CloudFormation stores what a request named (the
        # CDK's request conversion names the metric alarm for every trigger
        # its command line gives it).
        def kept_rollback_configuration(config)
          return nil if config.nil?

          RollbackConfiguration.new(
            triggers: (config.triggers || []).map do |trigger|
              trigger.is_a?(RollbackTrigger) ? trigger : RollbackTrigger.new(arn: trigger, type: RollbackTrigger::ALARM)
            end,
            monitoring_time_in_minutes: config.monitoring_time_in_minutes
          )
        end

        def refuse_protected(record)
          return unless record.termination_protection

          raise RubyCdk::PreconditionError, "Stack #{record.name} is protected from deletion (termination protection)"
        end

        def next_number
          @tick += 1
        end

        def later
          @tick += 1
          Time.utc(2026, 1, 1) + @tick
        end
      end

      # The S3 port. Buckets have owners, and a call that names the wrong owner
      # is refused, which is what the owner check is for.
      class ObjectStore
        include RubyCdk::Deploy::ObjectStore

        attr_reader :calls
        # { [ bucket, key ] => body }
        attr_reader :objects

        # base_url is where object_url places the bucket: the origin of the
        # endpoint a real client would have been built with.
        def initialize(base_url: "https://s3.#{CfnClient::REGION}.amazonaws.com")
          @base_url = base_url
          @owners = {}
          @objects = {}
          @calls = []
        end

        # Creates a bucket owned by an account. owner defaults to the account of the CloudFormation fake.
        def bucket(name, owner: CfnClient::ACCOUNT)
          @owners[name] = owner
          self
        end

        def bucket_state(name, expected_owner:)
          record(:bucket_state, name, nil, expected_owner)
          owner = @owners[name]
          return :absent if owner.nil?

          owner == expected_owner ? :mine : :foreign
        end

        def object_exists?(bucket, key, expected_owner:)
          record(:object_exists?, bucket, key, expected_owner)
          check_owner(bucket, expected_owner)
          @objects.key?([ bucket, key ])
        end

        def put(bucket, key, body:, expected_owner:)
          record(:put, bucket, key, expected_owner)
          check_owner(bucket, expected_owner)
          @objects[[ bucket, key ]] = body
        end

        def object_url(bucket, key)
          @calls << Call.new(operation: :object_url, args: [ bucket, key ], kwargs: {})
          "#{@base_url}/#{bucket}/#{key}"
        end

        # The operations, in the order they were called.
        def operations
          calls.map(&:operation)
        end

        private

        # The state of a bucket without recording the question.
        def state_of(bucket, expected_owner)
          owner = @owners[bucket]
          return :absent if owner.nil?

          owner == expected_owner ? :mine : :foreign
        end

        def check_owner(bucket, expected_owner)
          state = state_of(bucket, expected_owner)
          return if state == :mine

          reason = state == :absent ? "does not exist" : "belongs to another account than #{expected_owner}"
          raise RubyCdk::PreconditionError, "Bucket #{bucket} #{reason}, so the operation stops."
        end

        def record(operation, bucket, key, expected_owner)
          @calls << Call.new(operation: operation, args: [ bucket, key ].compact, kwargs: { expected_owner: expected_owner })
        end
      end

      # The output, recorded. What a question is answered is chosen when the
      # fake is built; everything else is kept for the assertions.
      class Output
        include RubyCdk::Deploy::Output

        attr_reader :calls

        # approvals answers ask, confirmations answers confirm and requests
        # answers request -- true, false, nil, a text, or an Array consumed in
        # order whose last answer repeats.
        def initialize(approvals: false, confirmations: false, requests: nil)
          @calls = []
          @approvals = answers_of(approvals)
          @confirmations = answers_of(confirmations)
          @requests = answers_of(requests)
        end

        def target(account:, region:, profile:)
          record(:target, account: account, region: region, profile: profile)
        end

        def changes(list, capabilities: nil)
          record(:changes, list, capabilities: capabilities)
        end

        # The answer is a boolean, as the port promises: exactly true for yes.
        def ask(question)
          record(:ask, question)
          next_answer(@approvals) == true
        end

        # confirmations are the texts that get typed.
        def confirm(text)
          record(:confirm, text)
          next_answer(@confirmations) == text
        end

        # The answer is the line that was typed, or nil for nobody there.
        def request(question)
          record(:request, question)
          next_answer(@requests)
        end

        def event(event)
          record(:event, event)
        end

        def outputs(hash)
          # Nothing is printed for an empty set of outputs, so nothing is kept.
          record(:outputs, hash) unless hash.nil? || hash.empty?
        end

        def failure(detail)
          record(:failure, detail)
        end

        def retained(list)
          record(:retained, list)
        end

        def announce(text)
          record(:announce, text)
        end

        # The calls of one operation, most recent last.
        def said(operation)
          calls.select { |call| call.operation == operation }
        end

        # Everything that was said, as text: what was printed, asked and announced.
        def transcript
          calls.flat_map { |call| call.args.map(&:to_s) }
        end

        # --- what was said, by kind. The names differ from the port's so that
        # a reader never hides the method the engine calls.

        # { account:, region:, profile: } for each target line.
        def targets
          said(:target).map(&:kwargs)
        end

        # The yes-or-no questions that were asked.
        def questions
          said(:ask).flat_map(&:args)
        end

        # The texts the person was asked to type.
        def confirmations
          said(:confirm).flat_map(&:args)
        end

        # The free-form questions that were asked, what an import's
        # identifiers are collected through.
        def typed_questions
          said(:request).flat_map(&:args)
        end

        # The capabilities shown with each change view.
        def shown_capabilities
          said(:changes).map { |call| call.kwargs[:capabilities] }
        end

        # The list of changes of each change view.
        def shown_changes
          said(:changes).map { |call| call.args.first }
        end

        def shown_events
          said(:event).flat_map(&:args)
        end

        # The outputs of each time they were given.
        def shown_outputs
          said(:outputs).flat_map(&:args)
        end

        def failures
          said(:failure).flat_map(&:args)
        end

        # The resources each destroy said it would keep.
        def shown_retained
          said(:retained).flat_map(&:args).flatten
        end

        def announcements
          said(:announce).flat_map(&:args)
        end

        private

        def record(operation, *args, **kwargs)
          @calls << Call.new(operation: operation, args: args, kwargs: kwargs)
        end

        # A list is taken as it is; anything else is the one answer, repeated.
        def answers_of(answer)
          answer.is_a?(Array) ? answer : [ answer ]
        end

        # The next of the scripted answers; the last one repeats.
        def next_answer(answers)
          answers.length > 1 ? answers.shift : answers.first
        end
      end
    end
  end
end
