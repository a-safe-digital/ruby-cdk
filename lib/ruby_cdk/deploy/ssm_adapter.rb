# frozen_string_literal: true

require "aws-sdk-ssm"
require_relative "../errors"
require_relative "sdk_adapters"

module RubyCdk
  module Deploy
    # The SSM client behind the parameter lookups of D-022, beside the EC2
    # one in the adapters component. Only the lookup command loads this file
    # (through the command line's client seam), so `synth` never loads the
    # AWS SDK and a deploy never loads the SSM gem.
    module Sdk
      # The lookup client of one region, built like every client: the region
      # is passed explicitly, the profile selects credentials.
      def self.ssm_client(region:, profile: nil, credentials: nil, stub_responses: false)
        SsmClient.new(region: region, profile: profile, credentials: credentials, stub_responses: stub_responses)
      end

      # The parameter lookups. What a query reads is shaped here, so that the
      # construct that reads the cache and this client agree on one answer
      # (the shape is written out in SSM::Parameter.from_lookup, and the file
      # is the contract):
      #
      #   "name"              the parameter's name, as AWS answers it
      #   "value"             its value, as AWS answered it when the lookup ran
      #   "type"              its type, as AWS reads it: String or StringList
      #   "owner_account_id"  the account the credentials are for, which the
      #                       lookup command has already checked against the
      #                       query's environment
      #   "region"            where the parameter lives
      #
      # The AWS call is the one the CDK's provider makes (aws-cdk-cli,
      # toolkit-lib ssm-parameters.ts): one get_parameter with the Name and
      # nothing else, no WithDecryption.
      class SsmClient
        attr_reader :raw

        def initialize(region:, profile: nil, credentials: nil, stub_responses: false)
          @profile = profile
          @credentials = credentials
          @stub_responses = stub_responses
          @raw = Aws::SSM::Client.new(**Sdk.options_for(region: region, profile: profile,
            credentials: credentials, stub_responses: stub_responses))
        end

        # The account the credentials are for, asked of STS with the same
        # region and profile as the EC2 client asks it. The lookup command
        # refuses a query whose env names another.
        def account
          Sdk.request { sts.get_caller_identity }.account
        end

        # The STS client, built on first use with the options the main
        # client was built with, so that a test stubs it the same way.
        def sts
          @sts ||= Aws::STS::Client.new(**Sdk.options_for(region: @raw.config.region, profile: @profile,
            credentials: @credentials, stub_responses: @stub_responses))
        end

        # The answer for one parameter query: the parameter of exactly that
        # name. A name is the whole query, as the CDK's is, so there is no
        # filter to narrow a refusal with; what is checkable is the name and
        # the environment the query ran against.
        def lookup_parameter(name:)
          parameter = read_parameter(name)
          unless parameter
            raise PreconditionError, "The parameter #{name} does not exist in account #{account}, region " \
              "#{region} (ssm get_parameter answers ParameterNotFound). Nothing was cached. The name is " \
              "the whole query, so there is no filter to narrow it with: check the name, and the profile and " \
              "region the query runs against (--profile NAME, --region NAME), then run `ruby-cdk lookup` again."
          end
          if parameter.type == "SecureString"
            raise PreconditionError, "The parameter #{name} is a SecureString. This lookup reads it without " \
              "decryption, as the CDK's provider reads it, and what AWS answers then is a KMS ciphertext that " \
              "differs on every call: written into the committed cache it would churn, and into a template it " \
              "would deploy the ciphertext, not the value. Nothing was cached. Read the parameter at deploy " \
              "time with the dynamic reference {{resolve:ssm-secure:#{name}}} instead."
          end

          {
            "name" => parameter.name,
            "value" => parameter.value,
            "type" => parameter.type,
            "owner_account_id" => account,
            "region" => region
          }
        end

        private

        def region
          @raw.config.region
        end

        # One get_parameter. SSM answers a parameter that is not there with
        # the ParameterNotFound error; the CDK's provider catches that name
        # and treats the call as answered and empty (ssm-parameters.ts), so
        # the refusal above can speak of the query and not of a failed
        # request.
        def read_parameter(name)
          Sdk.request { @raw.get_parameter(name: name) }.parameter
        rescue Sdk::RequestFailed => e
          raise unless e.code == "ParameterNotFound"

          nil
        end
      end
    end
  end
end
