# frozen_string_literal: true

# What tapioca loads before it writes the RBI files for the runtime gems.
# Regenerate them with `rake rbi:update`. The service gems define their
# classes behind autoloads, so the parts a lookup client touches are named
# here, not just the gem.
require "aws-sdk-cloudformation"
require "aws-sdk-s3"
require "aws-sdk-ec2"
require "aws-sdk-ssm"
require "aws-sdk-ssm/client"
require "aws-sdk-ssm/client_api"
require "aws-sdk-ssm/types"
require "aws-sdk-ssm/errors"
require "aws-sdk-ssm/waiters"
require "aws-sdk-ssm/endpoint_parameters"
require "aws-sdk-ssm/endpoint_provider"
require "aws-sdk-ssm/endpoints"
require "aws-sdk-ssm/resource"
require "aws-sdk-ssm/customizations"
require "thor"
require "zip"
