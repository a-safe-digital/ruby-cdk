# api

A function behind two triggers — an HTTP endpoint that proxies every request
to it and a schedule that calls it every five minutes — with the queue, the
topic and the parameter it is granted on and the secret its environment
carries: the Wave 8 constructs (`RubyCdk::SQS::Queue`, `RubyCdk::SNS::Topic`,
`RubyCdk::SSM::Parameter`, a `RubyCdk::SecretsManager::Secret` reference,
`RubyCdk::Events::Rule` with `Schedule`, `RubyCdk::ApiGateway::RestApi`)
beside the `IAM::Role` and the `Lambda::Function` of `examples/app`, and the
shape of the sandbox app that deployed and answered 200 on 2026-11-27. Where
the CDK says `new LambdaRestApi(this, "Api", { handler: fn })` (`aws-cdk` at
`c070afb54b9e4dbddd52a85a21077fe970354985`, Apache-2.0), the same API is
`RubyCdk::ApiGateway::RestApi.new(self, "Api", handler: function)`; where it
says `rule.addTarget(new targets.LambdaFunction(fn))`, the same target is
`schedule.add_target(function)`.

The point of this app is the grants and the permissions. The role is
least-privilege in four lines:

```ruby
queue.grant_send_messages(role)
queue.grant_consume_messages(role)
topic.grant_publish(role)
greeting.grant_read(role)
```

and the four statements those lines write are all the data permissions the
role has — no service-wide actions, no `*` resources. The role carries the
`AWSLambdaBasicExecutionRole` managed policy, which is what gives the
function its CloudWatch Logs permissions, exactly what the CDK's default
`ServiceRole` carries. Two services call the function themselves — API
Gateway and EventBridge — and a service principal carries no policy of its
own, so each gets an `AWS::Lambda::Permission` on the function instead of a
grant; the construct that wires it writes it.

## The three commands

```sh
ruby-cdk synth     # writes cdk.out/api.template.json and cdk.out/manifest.json,
                   # and prints the template
ruby-cdk deploy    # uploads the asset, shows the change set, asks, then deploys it
ruby-cdk destroy   # asks for the stack name, then deletes the stack
```

Run them from this directory: the app file is `cdk.rb`. The app pins an env —
account `111122223333`, region `eu-central-1` — because an asset needs a
concrete one: the name of its bucket is made of the account and the region,
and synthesis never calls AWS to discover them. **Replace both in `cdk.rb`
with your own before deploying**: a stack with an `env` deploys only into
that account and region.

For a deploy that does not stop to ask, add `--yes`.

One thing has to exist before the first deploy: the secret the function's
environment refers to, `api/db-password`, in the account and the region the
stack deploys to. Synthesis does not look it up — the reference is a string
in the template — so a missing secret surfaces at the deploy, when
CloudFormation reads it.

## What the stack is

`api/stack.rb` is a `RubyCdk::Stack` subclass whose `build` declares:

- one `RubyCdk::IAM::Role` trusted by `lambda.amazonaws.com`, carrying the
  basic-execution managed policy, named `unique_name("role", max_length: 64)`;
- one `RubyCdk::SQS::Queue` and one `RubyCdk::SNS::Topic`, both unnamed, so
  CloudFormation names them;
- one `RubyCdk::SSM::Parameter` of type `String`, unnamed as well:
  CloudFormation names it, and its `Ref` is that name, which is how the
  function is told it;
- one `RubyCdk::Lambda::Function` whose code is the asset, running
  `ruby4.0`, with the log group `/aws/lambda/<function name>` the function
  construct makes (kept 731 days), the role passed in above, and four
  environment variables: the queue's URL, the topic's ARN, the parameter's
  name, and `DB_PASSWORD`, the value of the secret reference;
- one `RubyCdk::Events::Rule` on `rate(5 minutes)`, with the function as its
  target;
- one `RubyCdk::ApiGateway::RestApi` with the function as its proxy, its two
  methods authorized with IAM;
- the four grants, and outputs for the function's name and ARN, the queue's
  URL and the topic's ARN — beside `ApiEndpoint`, the output the API
  construct writes itself.

The names come from `stack.unique_name`: stable across deploys, made of the
stack's env, so the log group always agrees with the function.

The log group is a stateful type: the template gives it
`DeletionPolicy: RetainExceptOnCreate` and `UpdateReplacePolicy: Retain`, the
defaults the root README's "Security defaults" describe. Everything else —
the queue, the topic, the parameter, the API and the function among it — is
deleted with the stack.

**The runtime.** The vendored resource specification puts no enum on
`Runtime`, so the identifier is not checked at synthesis. `ruby4.0` is the
runtime the constructs pin (dated in `lib/ruby_cdk/constructs/function.rb`);
when AWS retires it, pass `runtime:` with the current identifier.

## What the grants write

- `queue.grant_send_messages(role)` writes one statement: `sqs:SendMessage`,
  `sqs:GetQueueAttributes` and `sqs:GetQueueUrl` on the queue's ARN.
- `queue.grant_consume_messages(role)` writes one statement:
  `sqs:ReceiveMessage`, `sqs:ChangeMessageVisibility`, `sqs:GetQueueUrl`,
  `sqs:DeleteMessage` and `sqs:GetQueueAttributes`, on the same ARN.
- `topic.grant_publish(role)` writes one statement: `sns:Publish` on the
  topic's ARN.
- `greeting.grant_read(role)` writes one statement: `ssm:DescribeParameters`,
  `ssm:GetParameters`, `ssm:GetParameter` and `ssm:GetParameterHistory` on the
  parameter's ARN, which the construct builds from the name with one
  `Fn::Sub`.

All four are the CDK's own action lists, from `aws-sqs/lib/queue-base.ts`,
`aws-sns/lib/topic-base.ts` and `aws-ssm/lib/parameter.ts` at the pinned
commit. `ruby-cdk synth` prints them, the example's committed fixture pins
all four, and the queue's and the topic's lists are also pinned by the
ported tests in `test/cdk/constructs/`.

## What the permissions write

A grant lands on the role's policy, which a service principal does not have.
So the two constructs that point a service at the function write the
function's resource policy instead, one `AWS::Lambda::Permission` each. This
is what `ruby-cdk synth` writes for them, the long values on one line:

```json
"FnAllowEventRuleScheduleResource": {
  "Type": "AWS::Lambda::Permission",
  "Properties": {
    "Action": "lambda:InvokeFunction",
    "FunctionName": { "Fn::GetAtt": [ "FnResource", "Arn" ] },
    "Principal": "events.amazonaws.com",
    "SourceArn": { "Fn::GetAtt": [ "ScheduleResource", "Arn" ] }
  }
},
"FnApiPermissionApiResource": {
  "Type": "AWS::Lambda::Permission",
  "Properties": {
    "Action": "lambda:InvokeFunction",
    "FunctionName": { "Fn::GetAtt": [ "FnResource", "Arn" ] },
    "Principal": "apigateway.amazonaws.com",
    "SourceArn": { "Fn::Sub": [
      "arn:${AWS::Partition}:execute-api:${AWS::Region}:${AWS::AccountId}:${__ApiId}/*/*/*",
      { "__ApiId": { "Ref": "ApiResource" } } ] }
  }
}
```

EventBridge may invoke the function from the rule alone. API Gateway may
invoke it from the API's execution ARN — every stage, method and path, the
CDK's `arnForExecuteApi` default (`restapi.ts`), where the CDK writes one
permission per method (`integrations/lambda.ts`); here one permission covers
the proxy method and the root method. Both are the CDK's `addPermission`
(`function-base.ts`), and the sandbox run of 2026-11-27 proved the API
Gateway one necessary: without it the endpoint answered 500 on every call.

## The authorization

The API's two methods — `ANY` on `{proxy+}` and `ANY` on the root — carry
`AuthorizationType: AWS_IAM`, from the construct's `authorization: :aws_iam`.
It is the CDK's option at the pinned commit: `LambdaRestApi` takes every
`RestApiProps`, and `defaultMethodOptions: { authorizationType:
AuthorizationType.IAM }` is how a `LambdaRestApi` is told the same there
(`lambda-api.ts`, `restapi.ts`, `method.ts`). This repository's nag rule
`RC-APIGW-001` fails a method authorized with `NONE`, the construct's default
and the CDK's, so this example takes the option and no suppression.

What it means for a caller: the request is signed with AWS credentials
(Signature Version 4), and the caller needs `execute-api:Invoke` on the API's
execution ARN — `arn:aws:execute-api:<region>:<account>:<api id>/<stage>/...`,
the form API Gateway documents. An unsigned request is not let through.

## The secret reference

`RubyCdk::SecretsManager::Secret.from_name("api/db-password")` is the CDK's
`fromSecretNameV2`: a reference by name, not a construct. It builds no
resource, nothing enters the tree, and synthesis calls no AWS. Its
`secret_value` is CloudFormation's dynamic reference against the secret's
partial ARN, as one `Fn::Sub` over the pseudo parameters — and that is what
`DB_PASSWORD` holds in the template:

```
{{resolve:secretsmanager:arn:${AWS::Partition}:secretsmanager:${AWS::Region}:${AWS::AccountId}:secret:api/db-password:SecretString:::}}
```

CloudFormation resolves the reference when it creates or updates the
function, under the permission of whoever deploys: that principal needs
`secretsmanager:GetSecretValue` on the secret. It does so with the reference
written exactly as above — read on a real stack on 2026-11-29: the function's
environment held the secret's value, through the `Fn::Sub` and the partial ARN
built from the name. From then on it is the value
itself, not the reference, that sits in the function's environment: anyone
who can read the function's configuration can read it. The CloudFormation
documentation says the same of every dynamic reference — the secret value may
show up in the service whose resource it is used in.

The reference grants nothing. The function here reads the value from its
environment and never calls Secrets Manager, so its role carries no
`secretsmanager:` action. A function that reads the secret at run time needs
`secretsmanager:DescribeSecret` and `secretsmanager:GetSecretValue` on the
secret's ARN, as an `IAM::PolicyStatement` on its role. `secret.arn` is the
partial ARN, without the suffix Secrets Manager puts behind a secret's name,
so the statement's resource has to match that suffix: the CDK's own policies
write the partial ARN with `-??????` behind it (`secret.ts`,
`arnForPolicies`).

## The handler

`api/app.rb` is the whole deployment package: no SDK, no gem, nothing to
vendor. It answers two shapes of event:

- an API Gateway proxy event gets a `200` with a JSON body — the request id,
  the method and the path — so every method and every path answers;
- an EventBridge event, which carries `source: aws.events`, gets a line in
  the function's log and no response.

The handler puts nothing of the environment into a response or a log. It
does not call the queue, the topic or the parameter, which would need the
AWS SDK for Ruby: the SDK is not part of Lambda's runtime, and a function
that calls AWS vendors it into its package.

Change a byte of `api/app.rb` and the next deploy carries a new asset: the
hash of an asset is made of the bytes of its files. `exclude: ["stack.rb"]`
keeps the zip to the code Lambda runs.

## Files

```
cdk.rb          the app file: requires the gem, creates exactly one RubyCdk::App
api/stack.rb    the stack
api/app.rb      the code of the function: the file the asset zips
```
