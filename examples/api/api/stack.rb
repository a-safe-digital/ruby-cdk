# frozen_string_literal: true

require "ruby-cdk"

module Api
  # A function behind two triggers - an HTTP endpoint that proxies every
  # request to it, and a schedule that calls it - with the queue, the topic
  # and the parameter it is granted on and the secret its environment
  # carries: the curated constructs of Wave 8, after the CDK's LambdaRestApi
  # (aws-apigateway/lib/lambda-api.ts), the Lambda target of a rule
  # (aws-events-targets/lib/lambda.ts), its StringParameter (aws-ssm/lib/
  # parameter.ts) and its fromSecretNameV2 (aws-secretsmanager/lib/secret.ts),
  # all at c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0. Where the CDK
  # says `new LambdaRestApi(this, "Api", { handler: fn })`, the same API is
  # `RubyCdk::ApiGateway::RestApi.new(self, "Api", handler: function)`.
  #
  # The role is least-privilege: it is trusted by Lambda, carries the basic
  # execution policy that lets CloudWatch Logs keep the function's logs, and
  # is granted exactly the queue's send and consume, the topic's publish and
  # the parameter's read - four statements, and no action on anything else.
  # API Gateway and EventBridge call the function themselves and carry no
  # policy of their own, so each gets an AWS::Lambda::Permission on the
  # function instead of a grant, written by the construct that wires it.
  #
  # The names come from `unique_name`, which is stable across deploys and made
  # of the stack's env, so the function's log group - /aws/lambda/<function
  # name>, which the function construct makes - agrees with the function on
  # every synth and every deploy.
  class Stack < RubyCdk::Stack
    def build
      role = RubyCdk::IAM::Role.new(self, "Role",
        assumed_by: "lambda.amazonaws.com",
        managed_policy_arns: [ RubyCdk::Lambda::Function::BASIC_EXECUTION_POLICY_ARN ],
        role_name: unique_name("role", max_length: 64))

      queue = RubyCdk::SQS::Queue.new(self, "Jobs")
      topic = RubyCdk::SNS::Topic.new(self, "Events")
      greeting = RubyCdk::SSM::Parameter.new(self, "Greeting",
        value: "hello from Parameter Store",
        description: "A greeting the function is granted to read")

      # A reference to a secret that exists already: it builds no resource.
      secret = RubyCdk::SecretsManager::Secret.from_name("api/db-password")

      function = RubyCdk::Lambda::Function.new(self, "Fn",
        code: asset.zip(__dir__.to_s, exclude: [ "stack.rb" ]),
        handler: "app.handler",
        role: role,
        function_name: unique_name("fn"),
        environment: {
          "QUEUE_URL" => queue.queue_url,
          "TOPIC_ARN" => topic.arn,
          "GREETING_PARAMETER" => greeting.parameter_name,
          "DB_PASSWORD" => secret.secret_value
        })

      # The schedule calls the function every five minutes. add_target writes
      # the target and the permission EventBridge needs to reach the function.
      schedule = RubyCdk::Events::Rule.new(self, "Schedule",
        description: "Calls the function every five minutes",
        schedule: RubyCdk::Events::Schedule.rate(5, :minutes))
      schedule.add_target(function)

      # Every request to every path reaches the function as a proxy event, and
      # the construct writes the permission API Gateway needs. The methods
      # authorize with IAM: the construct's default, NONE, is open to every
      # caller and fails this repository's nag rule RC-APIGW-001.
      RubyCdk::ApiGateway::RestApi.new(self, "Api", handler: function, authorization: :aws_iam)

      # The grants: the least-privilege part, four lines for the whole app.
      queue.grant_send_messages(role)
      queue.grant_consume_messages(role)
      topic.grant_publish(role)
      greeting.grant_read(role)

      output("FunctionName", value: Fn.ref(function), description: "The name of the function")
      output("FunctionArn", value: Fn.get_att(function, "Arn"), description: "The ARN of the function")
      output("QueueUrl", value: queue.queue_url, description: "The URL of the jobs queue")
      output("TopicArn", value: topic.arn, description: "The ARN of the events topic")
    end
  end
end
