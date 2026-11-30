# frozen_string_literal: true

# Ported from the AWS CDK.
#
#   Origin:  packages/aws-cdk-lib/aws-lambda/test/function.test.ts, in aws/aws-cdk
#   Commit:  c070afb54b9e4dbddd52a85a21077fe970354985 (main, read on 2026-11-25)
#   Licence: Apache-2.0. The AWS CDK's test scenarios; this file's wording is this repository's.
#
# The origin holds 223 declarations: 208 test (two test.each tables, of two
# rows each), 11 it and 4 testDeprecated: 225 cases. Each ported one keeps its
# name, as a comment above the test, and what it expects. What changed to get
# there:
#
#   - The origin's `new Stack()` is `stack` here, `Template.fromStack` is
#     `template`.
#   - `new lambda.Function(stack, id, { code, handler, runtime })` is
#     RubyCdk::Lambda::Function.new(stack, id, code:, handler:, runtime:), and
#     the runtime is the String the CDK's Runtime carries ("nodejs24.x" for its
#     NODEJS_LATEST). The code of the origin's inline cases is a Hash in
#     CloudFormation's Code shape ({"ZipFile" => "foo"}), which this tool's
#     code: takes exactly as the CDK's Code.fromInline makes there.
#   - The logical ID is the ids above the resource joined, never hashed
#     (D-004, D-029): Function76856677 is FunctionResource, MyLambda's role is
#     MyLambdaServiceRoleResource.
#   - Managed policy ARNs are written as the literal
#     arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole, where
#     the origin's is an Fn::Join over the partition: this tool's templates
#     carry no partition pseudo parameter.
#
# Changed expectations, stated next to the test:
#
#   - "default function" and "adds policy permissions": the function carries
#     DependsOn of its role and of its log group, and the stack carries the
#     function's log group - an AWS::Logs::LogGroup named
#     /aws/lambda/<function name>, kept 731 days. The CDK creates no log group
#     and depends on the role only; this tool gives every function a real log
#     group with retention (architecture section 7 wins; the row is in
#     section 21). With no function name the origin's template shows none; the
#     ported cases carry one where the log group's name needs it.
#
# Not ported, with the reason:
#
#   Not ported because this tool does not have the feature (the count of each
#   bullet is the origin's own cases, by its describes):
#   - the inline-code runtime refusals (invalid runtime, incompatible
#     runtime): two. There is no Runtime model here; the identifier is a
#     String, by design.
#   - the imports (fromFunctionArn, fromFunctionName): two, and the
#     function's region and account taken from an ARN: two. Lookups of
#     existing resources are not in 0.1.0 (D-022).
#   - the DLQ cases (SQS and SNS dead letter queues, with and without
#     deadLetterQueueEnabled, and the two-queue refusal): eleven. No DLQ
#     props here.
#   - the tracing cases (active and pass-through, twice over the feature
#     flag, and disabled): five. No tracing prop here.
#   - runtime and handler set to FROM_IMAGE: one. No images here.
#   - Can use metricErrors: one. No metrics here.
#   - the event sources (addEventSource calls bind, a multi-tenant function
#     accepts an ApiEventSource and rejects non-API event sources, event
#     sources upon creation): four. No event source mapping in this wave.
#   - Provided Runtime returns the right values: one. There is no Runtime
#     model here.
#   - the layers (baked into the function version, with the feature flag,
#     incompatible, more than 5, added three ways, in a container function):
#     eight. No layers prop here.
#   - environment variables work in China and in an unspecified region: two.
#     A template carries no partition or region pseudo parameter here (the
#     managed policy ARN is written literally, see above).
#   - support reserved concurrent executions, and the kmsKeyArn and
#     environmentEncryption props: two. No such props in this wave.
#   - the log retention surface of the function block (specify log retention,
#     the two logRemovalPolicy refusals, logGroup is correctly returned, the
#     one LogRetention child construct): five. The function's log group here
#     is a real LogGroup construct of the stack; the CDK's custom-resource
#     route does not exist in this tool.
#   - imported lambda with an imported security group: one. The imports are
#     lookups (D-022).
#   - the event invoke config (with, tokens for maxEventAge and
#     retryAttempts, configureAsyncInvoke twice, on an imported lambda, the
#     deprecated version): five. No event invoke config or versions in this
#     wave.
#   - edge compatibility with env vars that can and cannot be removed: two.
#     No edge compatibility here.
#   - empty inline code is not allowed: one. This tool refuses an empty code
#     Hash of its own; the case is not among the ported ones.
#   - dlq is returned (Queue given, Topic given, set up by the CDK, not set
#     up): four. No DLQ props here.
#   - latestVersion (same version twice, the functionRef ARN): two. No
#     versions here.
#   - the profiling group cases (CDK created, client provided, client
#     imported, profiling false, client env vars twice, unsupported
#     runtime): seven. No profiling props here.
#   - the timeout cases (should be a cdk.Duration, should be optional): two.
#     The timeout is seconds here; the ported default case carries what the
#     two prove.
#   - the currentVersion logical id from the function hash: one. No versions
#     here.
#   - the filesystem cases (mount EFS, no VPC refusal, deps, localMountPath
#     format and length, a tokenized mount path, a security group across
#     stacks, s3files): eight. No filesystem props here.
#   - the S3 Files DirectS3Read cases (the two-row table, ENABLED rendered,
#     omitted, the grant, enabledWithoutGrant, auto): seven. No
#     S3FilesConfig here.
#   - the code config cases (only one of inline, s3 or imageConfig; handler
#     and runtime must be FROM_IMAGE with an image asset; imageUri and
#     imageConfig configured): five, and the code signing config default:
#     one. No image or signing surface in this wave.
#   - FunctionUrl (default options, all options, grantInvokeUrl): three. No
#     function URLs in this wave.
#   - SnapStart (set, used, runtime validation, arm64, EFS validation,
#     ephemeral limit, multi-tenant refusal, the four container image
#     cases): eleven. No SnapStart here.
#   - Recursive Loop protection (with, without, default): three. The
#     recursive-loop props are not carried.
#   - allowAllIpv6Outbound (true, without a VPC, with a securityGroup, with
#     securityGroups): four. No VPC surface in this wave.
#   - the architectures (deprecated recognized, recognized, both set
#     deprecated, only one allowed deprecated, readable): five. No
#     architecture prop in this wave.
#   - the name and description validations (name over 64 characters, an
#     invalid character, tokenized and unresolved, description over 256,
#     tokenized): five. This tool writes the name and the description as
#     they are given and validates neither length nor characters; the row is
#     reported, not carried (architecture section 21).
#   - called twice for the same service principal with different conditions,
#     and the four ADOT instrumentation cases: five. No principal classes
#     and no ADOT layer here.
#   - tenancy config (PER_TENANT, none): two; ephemeral storage (out of
#     bounds, set, unresolved tokens): three; the FunctionVersionUpgrade
#     description: one; a reserved environment variable: one; the 2.87.0
#     version hash stability: one. Props and a version-hash machine this
#     wave does not carry.
#   - the addPermission block (principalOrgID, the principal-kind refusal,
#     the two skipPermissions warnings, the three source condition cases,
#     the two unsupported-condition refusals, the two BYORole rows): eleven;
#     and the imported-Function permissions (resolved account, unresolved,
#     unresolved with allowPermissions, different account): four. The one
#     resource write is ported below; the principal-class cases are not,
#     because this tool has no principal classes - the principal is the
#     String as it is written (architecture section 21, the
#     account-id-as-principal row) - and the imports stay lookups (D-022).
#   - the annotations on IFunctions (without lambda:InvokeFunction, the four
#     currentVersion cases, permission on versions, on the latest version,
#     addAlias, the two alias rows): ten. No versions or aliases in this
#     wave.
#   - grantInvoke beyond the ported one (latestVersion, a version ARN, the
#     four principal kinds, called twice, the two imported roles, the five
#     imported functions): fourteen; grantInvokeCompositePrincipal (two
#     accounts, multiple types): two. This tool grants to constructs of its
#     own stack; the imports are lookups (D-022) and there are no versions.
#   - the VPC configuration block (both securityGroup and securityGroups,
#     allowAllOutbound with no VPC twice, a securityGroup with no VPC,
#     securityGroups with no VPC, vpcSubnets with no VPC, securityGroup with
#     allowAllOutbound, securityGroups with it, a default security group
#     from an empty list, no VPC with an empty list, an empty list with
#     allowAllOutbound, ipv6AllowedForDualStack with no VPC, set with a VPC,
#     set to false with a VPC): fourteen. No VPC surface in this wave.
#   - the latest node runtime regions (agnostic, commercial, china, adc,
#     govcloud, unsupported): six. The managed policy ARN is one literal
#     here (see above), so there is no partition table to carry.
#   - the CMCMK source KMS key cases (fromAsset, fromBucket,
#     fromCfnParameters, fromCustomCommand, each with and without a key):
#     eight. The code: of this wave is an asset zip or a CloudFormation Hash;
#     these code sources are not carried.
#   - the s3ObjectStorageMode cases (the two-row table, and not set by
#     default): three. Not carried here.
#   - the log-group feature flags (tags propagate to the log group, no
#     managed log group when the flag is unset) and the logRetention/logGroup
#     behaviour (throws if both, does not throw if only one, twice): five.
#     The function's log group here is a real LogGroup construct of the
#     stack; the CDK's feature flags do not exist.
#   - telemetry metadata redaction (enabled, disabled): two. The engine sends
#     no user agent.
#   - the L1 relationships (simple union, array of unions, array reference,
#     tokens passed as is): four. The L1 resource: is the way to write one;
#     these test the CDK's generated property classes, which this tool does
#     not generate.
#
# Parity: 225 cases in the origin; 6 ported; 219 not ported.

require "test_helper"
require "support/cdk_constructs"

class CdkConstructsFunctionTest < CdkConstructs::TestCase
  def test_default_function
    # Changed: the function carries DependsOn of its role and log group, and
    # the stack carries the function's log group (see the header).
    built = stack do
      RubyCdk::Lambda::Function.new(self, "MyLambda",
        code: { "ZipFile" => "foo" },
        handler: "index.handler",
        runtime: "nodejs24.x",
        function_name: "my-lambda")
    end

    template(built).has_resource_properties("AWS::IAM::Role", {
      "AssumeRolePolicyDocument" => {
        "Statement" => [ {
          "Action" => "sts:AssumeRole",
          "Effect" => "Allow",
          "Principal" => { "Service" => "lambda.amazonaws.com" }
        } ],
        "Version" => "2012-10-17"
      },
      "ManagedPolicyArns" => [ "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole" ]
    })

    template(built).has_resource("AWS::Lambda::Function", {
      "Properties" => {
        "Code" => { "ZipFile" => "foo" },
        "Handler" => "index.handler",
        "Role" => { "Fn::GetAtt" => [ "MyLambdaServiceRoleResource", "Arn" ] },
        "Runtime" => "nodejs24.x",
        "FunctionName" => "my-lambda"
      },
      "DependsOn" => [ "MyLambdaServiceRoleResource", "MyLambdaLogGroupResource" ]
    })

    template(built).has_resource_properties("AWS::Logs::LogGroup", {
      "LogGroupName" => "/aws/lambda/my-lambda",
      "RetentionInDays" => 731
    })
  end

  def test_function_without_layers_omits_layers_property
    built = stack do
      RubyCdk::Lambda::Function.new(self, "MyLambda",
        code: { "ZipFile" => "foo" },
        handler: "index.handler",
        runtime: "nodejs24.x")
    end

    template(built).has_resource_properties("AWS::Lambda::Function", {
      "Layers" => RubyCdk::Test.absent()
    })
  end

  def test_adds_policy_permissions
    built = stack do
      RubyCdk::Lambda::Function.new(self, "MyLambda",
        code: { "ZipFile" => "foo" },
        handler: "index.handler",
        runtime: "nodejs24.x",
        function_name: "my-lambda",
        initial_policy: [ RubyCdk::IAM::PolicyStatement.new(actions: [ "*" ], resources: [ "*" ]) ])
    end

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Statement" => [ { "Action" => "*", "Effect" => "Allow", "Resource" => "*" } ],
        "Version" => "2012-10-17"
      },
      "PolicyName" => "MyLambdaServiceRoleDefaultPolicy",
      "Roles" => [ { "Ref" => "MyLambdaServiceRoleResource" } ]
    })

    template(built).has_resource("AWS::Lambda::Function", {
      "DependsOn" => [ "MyLambdaServiceRoleResource", "MyLambdaLogGroupResource" ]
    })
  end

  def test_lambda_code_can_be_read_from_a_local_directory_via_an_asset
    # Changed: the asset bucket is this tool's own, named of the stack's env,
    # and the key is <asset hash>.zip; the hash is the bytes of the directory,
    # which the examples' snapshot tests pin. The key is matched as any value
    # here: what this case pins is that the Code names the bucket and the key,
    # not which bytes a temp directory hashes to.
    directory = handler_dir
    Dir.mkdir(directory) unless File.directory?(directory)
    File.write(File.join(directory, "index.py"), "def handler(event, context): return 42\n")

    built = stack(env: TEST_ENV) do
      RubyCdk::Lambda::Function.new(self, "MyLambda",
        code: asset.zip(directory),
        handler: "index.handler",
        runtime: "python3.9")
    end

    template(built).has_resource_properties("AWS::Lambda::Function", {
      "Code" => {
        "S3Bucket" => "ruby-cdk-assets-111122223333-eu-west-1",
        "S3Key" => RubyCdk::Test.any_value()
      },
      "Handler" => "index.handler",
      "Role" => { "Fn::GetAtt" => [ "MyLambdaServiceRoleResource", "Arn" ] },
      "Runtime" => "python3.9"
    })
  end

  def test_adds_iam_invoke_function
    # Changed: granted to a Role built in this stack (the origin's is the same,
    # an iam.Role), and the policy carries Roles; the function's logical ID is
    # FunctionResource. The statement names the qualified ARN and the plain
    # one, as the origin's does.
    built = stack do
      role = RubyCdk::IAM::Role.new(self, "Role", assumed_by: "1234")
      fn = RubyCdk::Lambda::Function.new(self, "Function",
        code: { "ZipFile" => "xxx" },
        handler: "index.handler",
        runtime: "nodejs24.x")
      fn.grant_invoke(role)
    end

    template(built).has_resource_properties("AWS::IAM::Policy", {
      "PolicyDocument" => {
        "Version" => "2012-10-17",
        "Statement" => [
          {
            "Action" => "lambda:InvokeFunction",
            "Effect" => "Allow",
            "Resource" => [
              { "Fn::Join" => [ "", [ { "Fn::GetAtt" => [ "FunctionResource", "Arn" ] }, ":*" ] ] },
              { "Fn::GetAtt" => [ "FunctionResource", "Arn" ] }
            ]
          }
        ]
      },
      "Roles" => [ { "Ref" => "RoleResource" } ]
    })
  end

  def test_can_be_used_to_add_permissions_to_the_lambda_function
    # Changed: the principal is the service principal's name as it is written
    # (this tool has no principal classes, see the header), sourceAccount is
    # this stack's account where the origin's is stack.account - the same Ref
    # of AWS::AccountId either way - the managed policy ARN is the literal
    # (see the header), and the function carries the log group's DependsOn
    # beside the role's.
    built = stack do
      fn = RubyCdk::Lambda::Function.new(self, "MyLambda",
        code: { "ZipFile" => "foo" },
        handler: "bar",
        runtime: "python3.14")
      fn.add_permission("S3Permission",
        action: "lambda:*",
        principal: "s3.amazonaws.com",
        source_account: Fn.ref("AWS::AccountId"),
        source_arn: "arn:aws:s3:::my_bucket")
    end

    template(built).has_resource_properties("AWS::IAM::Role", {
      "AssumeRolePolicyDocument" => {
        "Statement" => [ {
          "Action" => "sts:AssumeRole",
          "Effect" => "Allow",
          "Principal" => { "Service" => "lambda.amazonaws.com" }
        } ],
        "Version" => "2012-10-17"
      },
      "ManagedPolicyArns" => [ "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole" ]
    })

    template(built).has_resource("AWS::Lambda::Function", {
      "Properties" => {
        "Code" => { "ZipFile" => "foo" },
        "Handler" => "bar",
        "Role" => { "Fn::GetAtt" => [ "MyLambdaServiceRoleResource", "Arn" ] },
        "Runtime" => "python3.14"
      },
      "DependsOn" => [ "MyLambdaServiceRoleResource", "MyLambdaLogGroupResource" ]
    })

    template(built).has_resource_properties("AWS::Lambda::Permission", {
      "Action" => "lambda:*",
      "FunctionName" => { "Fn::GetAtt" => [ "MyLambdaResource", "Arn" ] },
      "Principal" => "s3.amazonaws.com",
      "SourceAccount" => { "Ref" => "AWS::AccountId" },
      "SourceArn" => "arn:aws:s3:::my_bucket"
    })
  end

  private

  # A directory for the handler's code, under the test's own.
  def handler_dir
    File.join(dir, "my-lambda-handler")
  end
end
