# frozen_string_literal: true

# The api app: one stack with a function behind two triggers - an HTTP
# endpoint that proxies every request to it and a schedule that calls it -
# with the queue, the topic and the parameter the function is granted on and
# the secret its environment carries: the curated constructs of Wave 8
# (docs/07-testing.md section 9), after the CDK's own LambdaRestApi
# (aws-apigateway/lib/lambda-api.ts) and its Lambda target of a rule
# (aws-events-targets/lib/lambda.ts).
#
# The app file. It requires the gem and creates exactly one RubyCdk::App; the
# stack is a class of its own, so that it can be built here and somewhere else,
# under another name.
#
# The env is pinned because an asset needs a concrete one: the name of the
# bucket its zip is uploaded to is made of the account and the region, and
# synthesis never calls AWS to discover them. Replace the account and the
# region with your own before deploying - a stack with an env deploys only
# into that account and region.
#
# Run it with the command line, from this directory (see README.md):
#
#   ruby-cdk synth
#   ruby-cdk deploy
#   ruby-cdk destroy
require "ruby-cdk"
require_relative "api/stack"

RubyCdk::App.new(env: RubyCdk::Env.new(account: "111122223333", region: "eu-central-1")) do |app|
  Api::Stack.new(app, "api")
end
