# frozen_string_literal: true

module RubyCdk
  module Deploy
    ChangeSet = Struct.new(:id, :status, :status_reason, :execution_status, :changes, keyword_init: true)
    Change = Struct.new(:action, :logical_id, :resource_type, :replacement, :detail, keyword_init: true)
    Event = Struct.new(:resource_status, :logical_id, :resource_type, :status_reason, :timestamp, keyword_init: true)
    StackResource = Struct.new(:logical_id, :status, :physical_id, keyword_init: true)
    Identity = Struct.new(:account, :region, :arn, keyword_init: true)
    # notification_arns is what the stack carries as its NotificationARNs; []
    # when it carries none. rollback_configuration is the stack's
    # RollbackConfiguration, or nil when it has none.
    StackInfo = Struct.new(:name, :id, :status, :outputs, :termination_protection, :notification_arns, :rollback_configuration,
      keyword_init: true)
    ListedStack = Struct.new(:name, :id, :status, keyword_init: true)

    # One entry of GetTemplateSummary's ResourceIdentifierSummaries: a resource
    # type and the property sets that identify an existing one of it for an
    # import. identifier_sets is an array of property-name arrays, one way to
    # identify the resource each: [["QueueName"]],
    # [["TableName"], ["TableArn"], ["TableStreamArn"]],
    # [["HostedZoneId", "Name"]].
    ResourceIdentifierSummary = Struct.new(:type, :identifier_sets, keyword_init: true)

    # One resource of a change set's ResourcesToImport: the logical id of the
    # resource in the template, its type, and the identifier properties that
    # name the existing physical one, as the CDK builds the entry
    # (api/resource-import/importer.ts:448-454 in aws/aws-cdk-cli).
    ResourceToImport = Struct.new(:logical_resource_id, :resource_type, :resource_identifier, keyword_init: true)

    # One rollback trigger of a stack, as CloudFormation describes it and as a
    # request names it. type is the type the alarm field carries; the command
    # line's ARNs are all metric alarms, the CDK's default
    # (RollbackTriggerType.ALARM, actions/deploy/index.ts:230-235 in
    # aws/aws-cdk-cli).
    RollbackTrigger = Struct.new(:arn, :type, keyword_init: true)

    # The type the command line's triggers are sent with.
    RollbackTrigger::ALARM = "AWS::CloudWatch::Alarm"

    # The rollback configuration of a stack operation: the ARNs of the
    # CloudWatch alarms CloudFormation monitors while the operation runs, at
    # most five of them, and the minutes it keeps watching after it. triggers
    # may be empty, which asks for the triggers on the stack to be cleared;
    # monitoring_time_in_minutes may be nil, which is the field not given.
    RollbackConfiguration = Struct.new(:triggers, :monitoring_time_in_minutes, keyword_init: true)

    # One property CloudFormation found different on a drifted resource, as
    # DescribeStackResourceDrifts carries it. difference_type is the AWS word:
    # ADD, REMOVE or NOT_EQUAL.
    PropertyDifference = Struct.new(:property_path, :expected_value, :actual_value, :difference_type, keyword_init: true)

    # One resource of a stack, as drift detection described it. status is the
    # AWS word: IN_SYNC, MODIFIED, DELETED, NOT_CHECKED or UNKNOWN.
    ResourceDrift = Struct.new(:logical_id, :physical_id, :resource_type, :status, :status_reason, :property_differences,
      keyword_init: true)

    # What drift detection answers while it runs and when it is done.
    # detection_status is DETECTION_IN_PROGRESS, DETECTION_COMPLETE or
    # DETECTION_FAILED; stack_drift_status is the stack's own word (IN_SYNC,
    # DRIFTED, UNKNOWN) and is set only once the detection is complete.
    DriftDetectionStatus = Struct.new(:detection_status, :stack_drift_status, :status_reason, keyword_init: true)

    # What stack_state answers.
    #
    #   :absent            no such stack, or DELETE_COMPLETE: create it
    #   :review            REVIEW_IN_PROGRESS: a change set was never executed; create it again
    #   :stable            *_COMPLETE and not one of the two below: update it
    #   :rollback_complete the creation failed and rolled back: delete it, then create it
    #   :rollback_failed   a rollback is waiting to be continued: refuse
    #   :busy              an operation is running: refuse
    STACK_STATES = %i[absent review stable rollback_complete rollback_failed busy].freeze

    # The state each CloudFormation stack status is in. This is the promise of
    # stack_state, so the table sits with the port: the adapter that answers
    # stack_state and the engine that acts on the answer read the same one.
    # The grouping is the CDK's (stack-status.ts in its CLI).
    module StackStatus
      IN_PROGRESS = "_IN_PROGRESS"
      REVIEW = "REVIEW_IN_PROGRESS"
      DELETED = "DELETE_COMPLETE"

      STATE = {
        DELETED => :absent,
        REVIEW => :review,
        "CREATE_COMPLETE" => :stable,
        "UPDATE_COMPLETE" => :stable,
        "UPDATE_ROLLBACK_COMPLETE" => :stable,
        "IMPORT_COMPLETE" => :stable,
        "IMPORT_ROLLBACK_COMPLETE" => :stable,
        # The CDK's isCreationFailure: only a delete is possible, then a new creation.
        "ROLLBACK_COMPLETE" => :rollback_complete,
        "ROLLBACK_FAILED" => :rollback_complete,
        # A rollback is waiting to be continued, for an update as for an import:
        # an IMPORT_COMPLETE stack whose update fails rolls back into
        # IMPORT_ROLLBACK_FAILED.
        "UPDATE_ROLLBACK_FAILED" => :rollback_failed,
        "CREATE_FAILED" => :rollback_failed,
        "UPDATE_FAILED" => :rollback_failed,
        "DELETE_FAILED" => :rollback_failed,
        "IMPORT_ROLLBACK_FAILED" => :rollback_failed
      }.freeze

      # The state of a stack status, or nil for a status this tool does not know.
      # nil is a stack that does not exist. REVIEW_IN_PROGRESS is looked up
      # before the rule for in-progress statuses, because it ends the same way.
      def self.state(status)
        return :absent if status.nil?
        return nil unless status.is_a?(String)

        STATE.fetch(status) { status.end_with?(IN_PROGRESS) ? :busy : nil }
      end
    end

    # How the engine talks to a person, or to --json and --quiet.
    module Output
      def target(account:, region:, profile:)
        Kernel.raise NotImplementedError
      end

      # capabilities are the ones the template needed; the change view says which.
      def changes(list, capabilities: nil)
        Kernel.raise NotImplementedError
      end

      # Asks a yes-or-no question. Returns true for yes.
      def ask(question)
        Kernel.raise NotImplementedError
      end

      # Asks the person to type text, exactly. Returns true only when they did.
      def confirm(text)
        Kernel.raise NotImplementedError
      end

      # Asks the person to type one line of free text, and answers the line:
      # the physical identifier a resource is imported under, the CDK's
      # free-form question beside ask's yes-or-no (its requestResponse,
      # user-input.ts). nil when nobody is there to type one.
      def request(question)
        Kernel.raise NotImplementedError
      end

      def event(event)
        Kernel.raise NotImplementedError
      end

      def outputs(hash)
        Kernel.raise NotImplementedError
      end

      def failure(detail)
        Kernel.raise NotImplementedError
      end

      def retained(list)
        Kernel.raise NotImplementedError
      end

      # Says what the engine is doing or about to do, when it is none of the above:
      # that a failed stack is being deleted, that a change set was left unexecuted.
      def announce(text)
        Kernel.raise NotImplementedError
      end
    end

    # The port to CloudFormation. Everything behind it is the AWS SDK, or a fake.
    module CfnClient
      def resolve_identity
        Kernel.raise NotImplementedError
      end

      def stack_state(name)
        Kernel.raise NotImplementedError
      end

      def stack_info(name)
        Kernel.raise NotImplementedError
      end

      # The parameters the stack was last deployed with: { parameter key => value }.
      def stack_parameters(name)
        Kernel.raise NotImplementedError
      end

      # The tags on the stack: an Array of { key:, value: }.
      def stack_tags(name)
        Kernel.raise NotImplementedError
      end

      # template is the JSON text of the template, sent inline; template_url,
      # when given, is the URL of the template placed in the bucket, and
      # template is nil then: CloudFormation takes one or the other, never
      # both (architecture §8). notification_arns, when given, is the SNS
      # topic ARNs of the request's NotificationARNs; nil leaves the field
      # out, and whatever the stack carries stays. rollback_configuration,
      # when given, is the RollbackConfiguration of the request; nil is the
      # field not given, and the triggers the stack has are left alone.
      # import_existing_resources is the request's ImportExistingResources,
      # sent either way, as the CDK sends it (deploy-stack.ts:640).
      # resources_to_import, when given, is the request's ResourcesToImport,
      # and the request's ChangeSetType is IMPORT because of it -- an import
      # runs as a change set of type IMPORT carrying the list, never as
      # CREATE with the field on (deploy-stack.ts:636-637). It is an Array of
      # ResourceToImport. No import, nil, and the field is not sent.
      def create_change_set(name, change_set_name, template:, change_set_type:, parameters:, tags:, capabilities:, on_stack_failure: nil,
        template_url: nil, notification_arns: nil, rollback_configuration: nil, import_existing_resources: false, resources_to_import: nil)
        Kernel.raise NotImplementedError
      end

      # The property sets that identify an existing resource of each type the
      # template uses, for an import: GetTemplateSummary's
      # ResourceIdentifierSummaries for the template, the call the CDK's
      # importer asks before it questions anybody
      # (api/deployments/deployments.ts:375-415,
      # api/resource-import/importer.ts:332-341). template is the JSON text
      # of the template to summarize. An Array of ResourceIdentifierSummary,
      # empty when CloudFormation names none.
      def resource_identifier_summaries(template)
        Kernel.raise NotImplementedError
      end

      # The direct update of a deployed stack, without a change set: the fast
      # path `deploy --hotswap` takes (architecture section 9). template is the
      # JSON text of the template, sent inline; template_url, when given, is
      # the URL of the template placed in the bucket, and template is nil
      # then: CloudFormation takes one or the other, never both (architecture
      # §8) -- the same contract create_change_set carries,
      # notification_arns and rollback_configuration included, which the CDK
      # puts on its UpdateStack too (deploy-stack.ts, commonPrepareOptions).
      # The template is the whole new one: CloudFormation updates what
      # differs and needs the rest to know what to keep.
      def update_stack(name, template:, parameters:, tags:, capabilities:, template_url: nil, notification_arns: nil, rollback_configuration: nil)
        Kernel.raise NotImplementedError
      end

      # The change set change_set_id names, by its ARN or by its name. One that
      # is not there -- never created, or already deleted -- raises
      # ChangeSetNotFound (errors.rb), which is CloudFormation's own answer and
      # is matched by its class, never by its words. The changes of an import
      # answer as any change set's do: one Change per resource, its action
      # "Import", its logical id and its type.
      def describe_change_set(name, change_set_id)
        Kernel.raise NotImplementedError
      end

      def execute_change_set(name, change_set_id, disable_rollback: false, retain_except_on_create: true)
        Kernel.raise NotImplementedError
      end

      # Deleting a change set that is not there is not an error, as it is not
      # one to CloudFormation: it answers success for a name it never saw.
      def delete_change_set(name, change_set_id)
        Kernel.raise NotImplementedError
      end

      def delete_stack(name)
        Kernel.raise NotImplementedError
      end

      def list_resources(name_or_id)
        Kernel.raise NotImplementedError
      end

      # Every stack that is not deleted.
      def list_stacks
        Kernel.raise NotImplementedError
      end

      # after is a Time: only the events newer than it, oldest first. nil asks for
      # the events of the operation in progress, leaving the moment to the client,
      # which knows the clock skew between this machine and AWS.
      def events(name_or_id, after:)
        Kernel.raise NotImplementedError
      end

      def get_template(name)
        Kernel.raise NotImplementedError
      end

      def update_termination_protection(name, enabled:)
        Kernel.raise NotImplementedError
      end

      # Optional. The events CloudFormation recorded while it validated a change
      # set that failed to be created. NotImplementedError, or any error, means
      # they cannot be read; the engine then reports the reason alone.
      def operation_events(name, change_set_id)
        Kernel.raise NotImplementedError
      end

      # Asks CloudFormation to start detecting the drift of a stack, and
      # answers the ID the detection runs under. The detection runs on
      # CloudFormation's side; describe_stack_drift_detection_status follows it.
      def detect_stack_drift(name_or_id)
        Kernel.raise NotImplementedError
      end

      # Where the detection that detection_id names has got to. Called until it
      # answers DETECTION_COMPLETE, or DETECTION_FAILED, which is the end of it.
      def describe_stack_drift_detection_status(detection_id)
        Kernel.raise NotImplementedError
      end

      # The drift of every resource of the stack, from the last completed
      # detection. Every page, so the list is never truncated: a truncated one
      # would read as resources unchecked, not as resources drifted. nil when
      # CloudFormation holds no drift results for the stack.
      def describe_stack_resource_drifts(name_or_id)
        Kernel.raise NotImplementedError
      end
    end

    # The port to S3. Every call takes the expected bucket owner.
    module ObjectStore
      # :mine, :foreign or :absent
      def bucket_state(name, expected_owner:)
        Kernel.raise NotImplementedError
      end

      def object_exists?(bucket, key, expected_owner:)
        Kernel.raise NotImplementedError
      end

      def put(bucket, key, body:, expected_owner:)
        Kernel.raise NotImplementedError
      end

      # The address the store would serve the object back from: the URL a
      # change set carries as TemplateURL (architecture §8). Derived from the
      # client's own region and endpoint configuration, so a partition shows
      # in the host and an overridden endpoint (AWS_ENDPOINT_URL, the
      # emulator) names itself.
      def object_url(bucket, key)
        Kernel.raise NotImplementedError
      end
    end
  end
end
