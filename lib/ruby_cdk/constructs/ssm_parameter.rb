# frozen_string_literal: true

require_relative "../errors"
require_relative "../fn"
require_relative "../lazy"
require_relative "../core/context"
require_relative "grant"

module RubyCdk
  module SSM
    # An SSM parameter: the port of the CDK's StringParameter and
    # StringListParameter (aws-ssm/lib/parameter.ts), read at commit
    # c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0.
    #
    #   RubyCdk::SSM::Parameter.new(stack, "Token",
    #     name: "/app/token", value: secret, type: :string)
    #   RubyCdk::SSM::Parameter.new(stack, "Hosts",
    #     value: ["a.internal", "b.internal"], type: :string_list)
    #
    # The CDK splits the two kinds over two classes; here one class takes
    # type: :string or :string_list, the two values the model lists for the
    # Type property, and writes Type accordingly. The CDK's StringParameter
    # writes ParameterType.STRING (parameter.ts:759), the StringListParameter
    # ParameterType.STRING_LIST (parameter.ts:889); a string list is joined
    # with a comma, as the CDK's Fn.join(',', props.stringListValue) is
    # (parameter.ts:890), and a literal list resolves to the joined string.
    #
    # The value may be an intrinsic - Fn.sub of a deploy-time value - and the
    # allowed_pattern is then not checked, as the CDK leaves unresolved tokens
    # alone (_assertValidValue, parameter.ts:915-925). The name checks are the
    # CDK's: at most 2048 characters and only letters, digits and .-_/
    # (validateParameterName, parameter.ts:929-937), and a name with a slash
    # must begin with one, as the ARN builder requires (util.ts:21-23).
    #
    # SecureString is refused: the CDK itself says a SecureString parameter
    # cannot be created directly (parameter.ts:311-315), the model lists only
    # String and StringList for Type, and a SecureString value is encrypted
    # with a KMS key - reading it needs kms:Decrypt on that key, which this
    # wave's grants cannot carry without a Key construct. Reference one with
    # Fn.sub("{{resolve:ssm-secure:...}}") on the reader's side instead, or
    # wait for the KMS Key construct.
    #
    # The ARN has no GetAtt on this type: it is built from the name, as the
    # CDK's arnForParameterName builds it (util.ts:17-46) - simple name and
    # path name read the same here, "parameter" then the name without its
    # leading slash. Built with Fn.sub over CloudFormation's own pseudo
    # parameters, so it works in a stack with no concrete env.
    #
    # The grants are the CDK's (parameter.ts:203-231, at the pinned commit):
    # read is ssm:DescribeParameters, ssm:GetParameters, ssm:GetParameter and
    # ssm:GetParameterHistory, in that order; write is ssm:PutParameter. All
    # on the ARN, to the principal's own policy. The CDK adds
    # encryptionKey.grantDecrypt/grantEncrypt beside them when the parameter
    # carries a KMS key prop; there is no key prop here, so no KMS actions
    # travel with the grant, as in the CDK without one.
    #
    #   Pwd = RubyCdk::SSM::Parameter.from_lookup(stack, "Pwd", name: "/app/db-password")
    #
    # from_lookup reads an existing parameter at synthesis, as the CDK's
    # StringParameter.valueFromLookup does (parameter.ts:637-661): its
    # provider is aws-cdk-cli's SSM one (toolkit-lib ssm-parameters.ts), which
    # makes one get_parameter call with the Name and nothing else, no
    # WithDecryption. As decision D-022 shapes it, the answer is read from
    # the context cache cdk.context.json beside the app file, which
    # `ruby-cdk lookup` writes and synth only reads: on a hit the construct
    # answers literals - the value, the type as AWS reads it, the parameter's
    # name - and synthesizes no resource, because the parameter exists; a
    # consumer writes the value literally, into an environment or a property,
    # the way a consumer of a looked-up VPC writes its ids. On a miss
    # from_lookup raises the error that names `ruby-cdk lookup`; this path
    # never calls AWS. The query needs the stack's concrete env, as the CDK
    # needs a concrete account and region for a context lookup
    # (context-provider.ts:167-172): the cache key carries them, and an
    # answer is never read for the wrong environment. The CDK's
    # defaultValue is not carried - its dummy would put
    # "dummy-value-for-<name>" into a template when the parameter is absent,
    # and here a parameter that is not there stops the synthesis with the
    # command - and neither is its additionalCacheKey: the cache key carries
    # the whole query already (Core::Context). A SecureString is refused by
    # the lookup command: read without decryption, as the CDK's provider
    # reads it, the answer is a per-call KMS ciphertext, which the committed
    # cache must not carry; the dynamic reference reads the value at deploy
    # time instead.
    class Parameter < Construct
      # The CDK's two createable types (parameter.ts:759, 889).
      TYPES = { string: "String", string_list: "StringList" }.freeze

      # The provider name in the context cache (the CDK's
      # SSM_PARAMETER_PROVIDER, cxschema.ContextProvider.SSM_PARAMETER_PROVIDER).
      # The key of one answer is "ssm:account=...:region=...:name=..."
      # (Core::Context.key).
      PROVIDER = "ssm"

      # The CDK's tiers (parameter.ts:343-356).
      TIERS = { standard: "Standard", advanced: "Advanced", intelligent_tiering: "Intelligent-Tiering" }.freeze

      # The CDK's data types (parameter.ts:329-338).
      DATA_TYPES = [ "text", "aws:ec2:image" ].freeze

      # The CDK's read actions, in its order (parameter.ts:209-214).
      READ_ACTIONS = [
        "ssm:DescribeParameters", "ssm:GetParameters", "ssm:GetParameter", "ssm:GetParameterHistory"
      ].freeze

      # The CDK's write action (parameter.ts:228).
      WRITE_ACTIONS = [ "ssm:PutParameter" ].freeze

      attr_reader :type

      # Reads an existing parameter whose answer the context cache beside the
      # app file already holds (the header above; the CDK's closest origin is
      # StringParameter.valueFromLookup, parameter.ts:637-661). The name is
      # the whole query and must be concrete, as every argument of the CDK's
      # lookups must ("All arguments to Vpc.fromLookup() must be concrete
      # (no Tokens)", vpc.ts:1414-1416). A miss raises the error that names
      # `ruby-cdk lookup`; this path never calls AWS.
      def self.from_lookup(scope, id, name:)
        LookedUp.read(scope, id, name: name)
      end

      def initialize(scope, id, value:, type: :string, name: nil, description: nil, allowed_pattern: nil,
        tier: nil, data_type: nil)
        super(scope, id)
        @type = valid_type(type)
        @name = valid_name(name)
        @description = valid_description(description)
        @tier = valid_tier(tier)
        @data_type = valid_data_type(data_type)
        @values = valid_values(value, allowed_pattern)

        @resource = resource("Resource", "AWS::SSM::Parameter",
          Name: @name,
          Type: TYPES[@type],
          Value: rendered_value,
          Description: @description,
          AllowedPattern: allowed_pattern,
          Tier: @tier,
          DataType: @data_type)
      end

      # The logical ID of the AWS::SSM::Parameter under this construct, so that
      # the parameter can sit in another resource's depends_on:.
      def logical_id
        @resource.logical_id
      end

      # The parameter's name: the one given, or the Ref of the resource, as the
      # CDK's parameterName is the resource's ref (parameter.ts:766).
      def parameter_name
        @name || Fn.ref(@resource)
      end

      # The parameter's ARN, built from the name (parameter.ts:767-770 and
      # util.ts, arnForParameterName).
      def arn
        Fn.sub("arn:${AWS::Partition}:ssm:${AWS::Region}:${AWS::AccountId}:parameter/${ParameterName}",
          "ParameterName" => @name ? @name.delete_prefix("/") : Fn.ref(@resource))
      end

      # Grants the read actions to the principal (parameter.ts:203-217). The
      # CDK adds a KMS grantDecrypt beside them when the parameter carries an
      # encryption key; there is no key prop here, so the four SSM actions
      # alone travel with the grant.
      def grant_read(principal)
        Constructs::Grant.add_to_principal(principal, READ_ACTIONS, [ arn ])
      end

      # Grants the write action (parameter.ts:222-231).
      def grant_write(principal)
        Constructs::Grant.add_to_principal(principal, WRITE_ACTIONS, [ arn ])
      end

      private

      # :secure_string is refused with the KMS implication spelled out; see the
      # header.
      def valid_type(value)
        return value if TYPES.key?(value)

        raise UsageError, "#{path}: type takes :string or :string_list (SecureString is not createable: the CDK " \
          "says so itself, parameter.ts:311-315, and reading one needs kms:Decrypt on its KMS key), got #{value.inspect}"
      end

      def valid_name(name)
        return nil if name.nil?
        raise UsageError, "#{path}: the name must be a String, got #{name.inspect}" unless name.is_a?(String)
        raise UsageError, "#{path}: name cannot be longer than 2048 characters." if name.length > 2048
        unless name.match?(%r{\A[/\w.-]+\z})
          raise UsageError, "#{path}: name must only contain letters, numbers, and the following 4 symbols .-_\/; got #{name}"
        end
        if name.include?("/") && !name.start_with?("/")
          raise UsageError, "#{path}: Parameter names must be fully qualified " \
            "(if they include \"/\" they must also begin with a \"/\"): #{name}"
        end

        name
      end

      def valid_description(description)
        return nil if description.nil?
        unless description.is_a?(String)
          raise UsageError, "#{path}: the description must be a String, got #{description.inspect}"
        end
        raise UsageError, "#{path}: Description cannot be longer than 1024 characters." if description.length > 1024

        description
      end

      def valid_tier(tier)
        return nil if tier.nil?
        return TIERS[tier] if TIERS.key?(tier)

        raise UsageError, "#{path}: tier takes #{TIERS.keys.map(&:inspect).join(", ")}, got #{tier.inspect}"
      end

      def valid_data_type(data_type)
        return nil if data_type.nil?
        return data_type if DATA_TYPES.include?(data_type)

        raise UsageError, "#{path}: data_type takes #{DATA_TYPES.map(&:inspect).join(" or ")}, got #{data_type.inspect}"
      end

      # The value: a String or an intrinsic for :string, a list of them for
      # :string_list. Literal values are checked against the allowed_pattern,
      # as the CDK checks them (parameter.ts:740-742, 874-876); intrinsics are
      # left alone, as its _assertValidValue leaves unresolved tokens.
      def valid_values(value, allowed_pattern)
        list = value.is_a?(Array) ? value : [ value ]
        if @type == :string && value.is_a?(Array)
          raise UsageError, "#{path}: a :string parameter takes one value, got an Array of #{value.length}"
        end
        list.each { |item| assert_value_kind(item) }
        list.each { |item| assert_valid_value(item, allowed_pattern) }
        list.each { |item| assert_no_comma(item) } if @type == :string_list
        list
      end

      # A value is a String, an intrinsic or a Lazy; anything else is refused
      # here rather than left for the value model, the way a physical name is.
      def assert_value_kind(item)
        return if item.is_a?(String) || item.is_a?(Hash) || item.is_a?(Lazy)

        raise UsageError, "#{path}: the value must be a String, an intrinsic or a Lazy, got #{item.inspect}"
      end

      # The CDK's _assertValidValue (parameter.ts:915-925): a literal is tested
      # with the pattern, unanchored, as RegExp#test is. A Hash (an intrinsic)
      # or a Lazy is left alone.
      def assert_valid_value(item, pattern)
        return if item.is_a?(Hash) || item.is_a?(Lazy)
        return if pattern.nil?
        unless pattern.is_a?(String)
          raise UsageError, "#{path}: allowed_pattern must be a String, got #{pattern.inspect}"
        end

        begin
          regexp = Regexp.new(pattern)
        rescue RegexpError => e
          raise UsageError, "#{path}: allowed_pattern is not a regular expression: #{e.message}"
        end
        return if item.is_a?(String) && regexp.match?(item)

        raise UsageError, "#{path}: The supplied value (#{item}) does not match the specified allowedPattern (#{pattern})"
      end

      # The CDK's StringListParameter check (parameter.ts:870-872).
      def assert_no_comma(item)
        return unless item.is_a?(String) && item.include?(",")

        raise UsageError, "#{path}: Values of a StringList SSM Parameter cannot contain the ',' character. " \
          "Use a string parameter instead."
      end

      # The comma-joined value of a string list, as the CDK writes it
      # (parameter.ts:890); a literal list resolves to the joined string, as
      # the CDK's resolved template shows it.
      def rendered_value
        return Fn.join(",", @values) if @type == :string_list

        @values.first
      end
    end

    # The looked-up parameter, reached through Parameter.from_lookup: a tree
    # node that synthesizes no resources. The parameter exists; what the
    # construct answers are the literals the cache holds - the value, the
    # type as AWS reads it, the name - so a consumer writes them literally,
    # with no Fn::GetAtt, no dynamic reference and no Fn::ImportValue
    # anywhere. The resource side of the created Parameter - the logical ID
    # and the grants, which the CDK puts on the StringParameter class and not
    # on the IStringParameter interface its imports answer (parameter.ts:203) -
    # is refused here: nothing of this stack carries it.
    class Parameter
      class LookedUp < Construct
        # The nearest Stack carries the env the query is cached under.
        def self.read(scope, id, name:)
          stack = lookup_stack(scope, id)
          unless stack.env
            raise UsageError, "#{stack.path}: Cannot retrieve value from context provider " \
              "#{PROVIDER} since account/region are not specified at the stack level. " \
              "Configure \"env\" with an account and region when you define your stack."
          end
          query = Context::Query.new(provider: PROVIDER, account: stack.env.account, region: stack.env.region,
            args: lookup_args(id, scope, name))
          cache = stack.app.context_file
          unless cache
            raise UsageError, "#{stack.path}: the App has no context cache to read: an App built from an app " \
              "file reads #{Context::FILE_NAME} from the file's directory. Run the command from the app's " \
              "directory, or build the App with App.build!."
          end

          where = "the Parameter #{id.inspect} of the stack #{stack.stack_name.inspect}"
          answer = validate_answer(Context.answer(cache, query, where: where), cache, query)
          new(scope, id, answer)
        end

        # Every attribute answers the literal of the answer.
        def initialize(scope, id, answer)
          super(scope, id)
          @answer = answer
        end

        # The parameter's name, as the cache holds it: the one the query asked for.
        def parameter_name
          @answer.fetch("name")
        end

        # The value, as AWS answered it when the lookup ran.
        def value
          @answer.fetch("value")
        end

        # The type, as AWS reads the parameter: "String" or "StringList", the
        # same strings the created Parameter writes into the Type property.
        def type
          @answer.fetch("type")
        end

        # The parameter's ARN, built from the name as the created Parameter
        # builds it (util.ts, arnForParameterName, one Fn::Sub): the name is
        # literal, and the environment stays CloudFormation's pseudo
        # parameters, so the string resolves where the stack deploys.
        def arn
          Fn.sub("arn:${AWS::Partition}:ssm:${AWS::Region}:${AWS::AccountId}:parameter/${ParameterName}",
            "ParameterName" => parameter_name.delete_prefix("/"))
        end

        # No resource to name: the parameter exists, and where a Ref of a
        # created parameter was meant, parameter_name is what a consumer
        # writes.
        def logical_id
          raise_lookup_has_no_resource("logical_id")
        end

        # The grants are methods of the created Parameter; a looked-up
        # parameter answers literals only. The four read actions on its ARN
        # can be added to a principal's policy with the IAM construct
        # directly.
        def grant_read(_principal)
          raise_lookup_has_no_resource("grant_read")
        end

        def grant_write(_principal)
          raise_lookup_has_no_resource("grant_write")
        end

        private

        # The answer this construct reads, as the lookup provider wrote it:
        # "name", "value", "type", "owner_account_id" and "region", the last
        # two checked against the key by Core::Context.answer. An entry of
        # another shape is refused, not partly read: a cache this tool did
        # not write is a hand edit. The value is read as a String and nothing
        # more: SSM writes no empty value, and an answer with an absent one
        # is refused with the rest.
        def self.validate_answer(answer, cache, query)
          return answer if answer["name"].is_a?(String) && !answer["name"].empty? &&
            answer["value"].is_a?(String) && answer["type"].is_a?(String) && !answer["type"].empty?

          raise PreconditionError, "The cache #{cache} answers #{query.key} with an entry this tool did not write: " \
            "an SSM answer carries name, value, type, owner_account_id and region. " \
            "Remove the entry and run `ruby-cdk lookup` again."
        end

        def self.lookup_stack(scope, id)
          stack = scope.is_a?(Construct) ? scope.stack : nil
          return stack if stack

          raise UsageError, "Parameter.from_lookup is made in a Stack: Parameter.from_lookup(stack, " \
            "#{id.inspect}), got #{scope.inspect} as its scope"
        end

        # The query's one argument as a flat pair for the cache key
        # (Core::Context): the name, concrete.
        def self.lookup_args(id, scope, name)
          where = "#{scope.path}: the Parameter #{id.inspect}"
          unless name.is_a?(String) && !name.empty?
            raise UsageError, "#{where}: all arguments to from_lookup must be concrete: name takes the " \
              "parameter's name String, got #{name.inspect}"
          end

          { "name" => name }.freeze
        end

        def raise_lookup_has_no_resource(what)
          raise UsageError, "#{path}: a looked-up parameter synthesizes no resources, so it answers no #{what}; " \
            "the parameter exists, and #{path}.parameter_name and #{path}.arn are the literals a consumer writes."
        end
      end
    end
  end
end
