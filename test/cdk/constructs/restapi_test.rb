# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk-lib/aws-apigateway/test/restapi.test.ts,
#            packages/aws-cdk-lib/aws-apigateway/test/lambda-api.test.ts and
#            packages/aws-cdk-lib/aws-apigateway/test/integrations/lambda.test.ts,
#            in aws/aws-cdk
#   Commit:  c070afb54b9e4dbddd52a85a21077fe970354985 (main, read on 2026-11-27)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is this repository's.
#
# The origins have 87 cases (80 test declarations - two of them test.each
# tables, of two and three rows - 5 testDeprecated and 2 it), 13 and 14 (12
# declarations, one a test.each of three rows): 114 between them. The
# construct behind this file is the CDK's LambdaRestApi over the RestApi it
# extends - the REST API with the Lambda proxy - which is the slice of the
# three files this wave carries.
#
# What changed to get there:
#
#   - The origin's `new cdk.Stack()` is `stack` here, `Template.fromStack` is
#     `template`; the logical ID is the ids above the resource joined, never
#     hashed (D-004, D-029): lambdarestapiAAD10924 is lambdarestapiResource.
#   - The origin's `code: lambda.Code.fromInline('boom')` and a runtime are a
#     Hash in CloudFormation's Code shape here, and the runtime is this
#     tool's default (architecture section 21).
#   - The integration URI is one Fn::Sub over the pseudo parameters, where
#     the CDK renders Fn::Join over the same five parts.
#   - A construct id here must be alphanumeric, where the CDK hashes
#     whatever it is given: lambdarestapi for the origin's lambda-rest-api.
#
# Not ported, with the reason (the count of each bullet is the origin's own
# cases, by its describes):
#
#   Not ported because this tool does not have the feature:
#   - the integrations file beyond the one case ported: minimal setup,
#     allowTestInvoke refused and allowed, proxy disabled, the ANY
#     permission's "*", an imported RestApi, the two fingerprint cases, bind
#     with an imported function, the permission reuse across integrations,
#     and the responseTransferMode table (three rows): thirteen. The proxy is
#     fixed here, the permission is always the API-scoped one, and there is
#     no response transfer mode.
#   - the lambda-api file beyond the one case ported: the function Alias,
#     proxy: false and the model it asks the user to define, the
#     AWS_PROXY-always case beside it, defaultIntegration refused, the two
#     CORS cases, the two integrationOptions cases, and the
#     deployOptions-variables validation: nine. A proxy is always on here and
#     no integration options are taken.
#   - the prop-injection describes (Applying LambdaRestApi and RestApi,
#     LambdaRestApi only, RestApi only): three. There is no property
#     injection here; the construct takes its props directly.
#   - the plain RestApi surface: minimal setup, defaultChild, fails in
#     synthesis without methods, addResource twice, addMethod, resourcePath,
#     resource path validation, deployOptions with deploy disabled, the
#     Deployment description, CloudWatch role created and its feature flag,
#     the url and urlForPath guards (three), executeApiArn (four), endpoint
#     types and configurations (four, the two-row table included), the IPv4
#     private refusal, cloneFrom, the dependency on the rest api,
#     defaultIntegration at any level, addApiKey, addModel (two),
#     addRequestValidator, the two output cases, the deprecated restApi/api
#     pair, RestApi minCompressionSize and the two deprecated
#     minimumCompressionSize refusals, and the two CloudWatch removal
#     policy cases: forty-two. Each arrives with the construct it needs; the
#     L1 resources remain the way to write one.
#   - the CloudWatch role and the AWS::ApiGateway::Account: this tool writes
#     neither - an account-wide effect per API is not a safe default to
#     write silently (architecture section 21), so the ported template has no
#     role, no Account and no DependsOn on the stage from one. Their cases
#     are counted in the RestApi surface above.
#   - the imports (fromRestApiId, fromRestApiAttributes, with restApiName):
#     three. Lookups of existing resources are not in 0.1.0 (D-022).
#   - SpecRestApi: add Methods and Resources, the endpoint cases (four), the
#     deprecated addApiKey, the CloudWatch feature flag, minimumCompression,
#     binaryMediaTypes, disableExecuteApiEndpoint (four), the url property,
#     the apiKeyRequired override, and the mode table (three rows): eighteen.
#     There is no apiDefinition here.
#   - the SpecRestApi metrics (metric and the seven named metrics): eight.
#     No metrics here.
#   - the SpecRestApi descriptions (set, not set): two. The description prop
#     is not carried.
#   - the resource policies (RestApi, RestApi with policy provided,
#     SpecRestApi, SpecRestApi with policy provided, and the two imported
#     refusals): six. A REST API has no policy of its own here; grants go to
#     the principal's policy.
#   - grantInvokeFromVpcEndpointOnly (once, multiple endpoints, twice with
#     different endpoints, twice with the same): four. There are no VPC
#     endpoints here.
#   - telemetry metadata redaction (enabled, disabled): two. The engine sends
#     no user agent.
#
# The fifth test is this tool's own, no case of the origins: the function of
# the sandbox run of 2026-11-27 used twice, two APIs against it, so the D-029
# snapshot pins the two permissions and their ids.
#
# Parity: 114 cases in the origin; 4 ported; 110 not ported; 5 tests.

require "test_helper"
require "support/cdk_constructs"

class CdkConstructsRestApiTest < CdkConstructs::TestCase
  def test_lambda_rest_api_defines_a_rest_api_with_lambda_proxy_integration
    # Changed: the Fn::Sub URI and this tool's logical ids and code shape
    # (see the header); the origin's "can't customize further" throw is not
    # ported - there is no addResource to call.
    built = stack do
      handler = RubyCdk::Lambda::Function.new(self, "handler",
        code: { "ZipFile" => "boom" }, handler: "index.handler")
      RubyCdk::ApiGateway::RestApi.new(self, "lambdarestapi", handler: handler)
    end
    template = template(built)

    template.has_resource_properties("AWS::ApiGateway::Resource", {
      "PathPart" => "{proxy+}"
    })
    template.has_resource_properties("AWS::ApiGateway::Method", {
      "HttpMethod" => "ANY",
      "ResourceId" => { "Ref" => "lambdarestapiProxy" },
      "RestApiId" => { "Ref" => "lambdarestapiResource" },
      "AuthorizationType" => "NONE",
      "Integration" => {
        "IntegrationHttpMethod" => "POST",
        "Type" => "AWS_PROXY",
        "Uri" => {
          "Fn::Sub" => [
            "arn:${AWS::Partition}:apigateway:${AWS::Region}:lambda:path/2015-03-31/functions/${FunctionArn}/invocations",
            { "FunctionArn" => { "Fn::GetAtt" => [ "handlerResource", "Arn" ] } }
          ]
        }
      }
    })
  end

  def test_rest_api_name_is_set_correctly
    # Changed: the origin reads myapi.restApiName off the construct; the same
    # two facts are read off the synthesized templates here.
    built = stack do
      handler = RubyCdk::Lambda::Function.new(self, "handler",
        code: { "ZipFile" => "boom" }, handler: "index.handler")
      RubyCdk::ApiGateway::RestApi.new(self, "myapi", handler: handler)
      RubyCdk::ApiGateway::RestApi.new(self, "yourapi", handler: handler, rest_api_name: "namedapi")
    end
    template = template(built)

    template.has_resource_properties("AWS::ApiGateway::RestApi", { "Name" => "myapi" })
    template.has_resource_properties("AWS::ApiGateway::RestApi", { "Name" => "namedapi" })
  end

  def test_name_is_defaulted_to_resource_physical_name
    # Changed: the origin passes deploy: false and cloudWatchRole: false,
    # which are not options here - the deployment is always made and no
    # CloudWatch role is ever written (see the header). The name default, the
    # construct's id, is the case.
    built = stack do
      handler = RubyCdk::Lambda::Function.new(self, "handler",
        code: { "ZipFile" => "boom" }, handler: "index.handler")
      RubyCdk::ApiGateway::RestApi.new(self, "restapi", handler: handler)
    end

    template(built).has_resource_properties("AWS::ApiGateway::RestApi", {
      "Name" => "restapi"
    })
  end

  def test_scope_permission_to_method_set_to_false_creates_api_scoped_permission
    # Changed: this construct always writes the API-scoped permission - there
    # are no integration options here (see the header) - and the origin's
    # Fn::Join over the five parts is one Fn::Sub over the same parts, as the
    # SSM parameter ARN is (architecture section 21).
    built = stack do
      handler = RubyCdk::Lambda::Function.new(self, "handler",
        code: { "ZipFile" => "foo" }, handler: "index.handler")
      RubyCdk::ApiGateway::RestApi.new(self, "myapi", handler: handler)
    end

    template(built).resource_count_is("AWS::Lambda::Permission", 1)
    template(built).has_resource_properties("AWS::Lambda::Permission", {
      "Action" => "lambda:InvokeFunction",
      "FunctionName" => { "Fn::GetAtt" => [ "handlerResource", "Arn" ] },
      "Principal" => "apigateway.amazonaws.com",
      "SourceArn" => {
        "Fn::Sub" => [
          "arn:${AWS::Partition}:execute-api:${AWS::Region}:${AWS::AccountId}:${__ApiId}/*/*/*",
          { "__ApiId" => { "Ref" => "myapiResource" } }
        ]
      }
    })
  end

  def test_the_api_and_its_function_used_twice_get_two_distinct_permissions
    # This tool's own case (see the header): one function, two APIs against it,
    # the shape the sandbox run of 2026-11-27 proved. D-029 joins the ids in
    # front of each resource's own, so both permissions sit under the
    # function's id and each names its own API in the SourceArn.
    built = stack do
      handler = RubyCdk::Lambda::Function.new(self, "handler",
        code: { "ZipFile" => "boom" }, handler: "index.handler")
      RubyCdk::ApiGateway::RestApi.new(self, "oneapi", handler: handler)
      RubyCdk::ApiGateway::RestApi.new(self, "twoapi", handler: handler)
    end

    template(built).template_matches(with_format_version(
      "Resources" => {
        "handlerApiPermissiononeapiResource" => {
          "Type" => "AWS::Lambda::Permission",
          "Properties" => {
            "Action" => "lambda:InvokeFunction",
            "FunctionName" => { "Fn::GetAtt" => [ "handlerResource", "Arn" ] },
            "Principal" => "apigateway.amazonaws.com",
            "SourceArn" => {
              "Fn::Sub" => [
                "arn:${AWS::Partition}:execute-api:${AWS::Region}:${AWS::AccountId}:${__ApiId}/*/*/*",
                { "__ApiId" => { "Ref" => "oneapiResource" } }
              ]
            }
          }
        },
        "handlerApiPermissiontwoapiResource" => {
          "Type" => "AWS::Lambda::Permission",
          "Properties" => {
            "Action" => "lambda:InvokeFunction",
            "FunctionName" => { "Fn::GetAtt" => [ "handlerResource", "Arn" ] },
            "Principal" => "apigateway.amazonaws.com",
            "SourceArn" => {
              "Fn::Sub" => [
                "arn:${AWS::Partition}:execute-api:${AWS::Region}:${AWS::AccountId}:${__ApiId}/*/*/*",
                { "__ApiId" => { "Ref" => "twoapiResource" } }
              ]
            }
          }
        }
      }
    ))
  end
end
