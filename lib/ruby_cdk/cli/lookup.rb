# frozen_string_literal: true

require "json"
require_relative "failure"

module RubyCdk
  module Cli
    # `lookup`: the command of decision D-022. The app is synthesized once
    # with the cache as it is; every query the cache does not answer stops
    # the synthesis with a Context::Miss, and this command answers it
    # against AWS through the EC2 adapter, writes the answer into
    # cdk.context.json beside the app file, and synthesizes again, until the
    # app synthesizes whole. `synth` itself never calls AWS: it refuses with
    # the command to run, which is this one.
    #
    # Each answer is written as soon as it is read, so a query that fails
    # later leaves the earlier ones cached. The account and region of a
    # query are the stack's env, and the credentials must be the query's
    # account, as a deploy into an env must (architecture section 13): the
    # cache entry names the environment it is valid for, and synthesis never
    # reads one for another.
    module Lookup
      # Answers every pending query of the app. Takes no stack names: the
      # app file builds every stack, so every query of every stack is
      # pending. Answers the exit code.
      def self.run(session, names)
        unless names.empty?
          raise Usage.new("`ruby-cdk lookup` takes no stack names, got #{names.join(", ")}: the app file builds " \
            "every stack, so the command answers every query of every stack.",
            next_step: "Run `ruby-cdk lookup` without arguments.")
        end

        io = session.io
        cache = cache_path(session)
        io.debug("lookup: the context cache is #{cache}")

        answered = {}
        manifest = synthesize(session, answered, cache)
        report(session, cache, answered, manifest)
        Cli::SUCCESS
      end

      # Synthesizes until the app holds no query the cache fails to answer,
      # answering each miss as it is met and writing it into the cache at
      # once. Returns the manifest of the synthesis that came whole.
      def self.synthesize(session, answered, cache)
        loop do
          begin
            return session.manifest
          rescue RubyCdk::Context::Miss => miss
            raise AnsweredTwice.new(miss, answered[miss.key]) if answered.key?(miss.key)

            answered[miss.key] = { query: miss.query, where: miss.where, answer: answer_one(session, miss, cache) }
            session.io.debug("lookup: answered #{miss.key}, synthesizing again")
          end
        end
      end

      # cdk.context.json beside the app file, the file synthesis reads.
      def self.cache_path(session)
        app_file = File.expand_path(session.options.app.to_s)
        unless File.file?(app_file)
          raise Usage.new("There is no app file at #{app_file}",
            next_step: "Run `ruby-cdk lookup` from the app's directory, or with --app PATH (the default is cdk.rb).")
        end

        File.expand_path(RubyCdk::Context::FILE_NAME, File.dirname(app_file))
      end

      # One query, answered: the environment is checked against the
      # credentials and the command line before anything is asked, the
      # query's adapter reads the answer, and it is written into the cache at
      # once.
      def self.answer_one(session, miss, cache)
        query = miss.query
        refuse_region(session, query)
        io = session.io
        io.say("Looking up #{query.describe.empty? ? "every VPC" : query.describe} " \
          "for account #{query.account} in #{query.region} (#{miss.where})...") unless silent?(session)

        client = client_for(session, query)
        account = client.account
        if account != query.account
          raise PreconditionError, "The credentials are for account #{account}, but the query is for " \
            "#{query.account}, the stack's env: the answer would not be valid where the stack deploys. " \
            "Nothing was cached. Check the profile (--profile NAME), then run `ruby-cdk lookup` again."
        end
        if session.options.account && session.options.account != account
          raise PreconditionError, "--account #{session.options.account} was given, but the credentials are for " \
            "account #{account}. Nothing was cached. Run `ruby-cdk lookup` again with --account #{account} " \
            "or without --account."
        end

        answer = answer_query(client, query)
        entries = RubyCdk::Context.read(cache)
        entries[miss.key] = answer
        RubyCdk::Context.write(cache, entries)
        answer
      end

      # The client of one query, through the command line's one client seam:
      # the EC2 one answers a "vpc" query, the SSM one an "ssm" query. Each
      # kind names its client and its arguments here; the environment checks,
      # the cache write and the re-synthesis are one flow for every kind.
      def self.client_for(session, query)
        case query.provider
        when "vpc" then session.aws.ec2_client(profile: session.options.profile, region: query.region)
        when "ssm" then session.aws.ssm_client(profile: session.options.profile, region: query.region)
        else raise PreconditionError, unknown_provider(query)
        end
      end

      # The one call of a query, as the adapter takes the arguments: the
      # "vpc-id" and the tags of a VPC query, the bare name of a parameter.
      def self.answer_query(client, query)
        case query.provider
        when "vpc" then client.lookup_vpc(vpc_id: query.args["vpc-id"], tags: query_tags(query))
        when "ssm" then client.lookup_parameter(name: query.args["name"])
        else raise PreconditionError, unknown_provider(query)
        end
      end

      # No construct makes a query of another kind; this is a bug and not a
      # state a person can fix.
      def self.unknown_provider(query)
        "No adapter answers a #{query.provider} lookup (the key #{query.key} names it). Report it as a bug in ruby-cdk."
      end

      # --region names the region every client of the run is built for; a
      # query of another stack env would write an answer into the wrong
      # region's key.
      def self.refuse_region(session, query)
        wanted = session.options.region
        return unless wanted && wanted != query.region

        raise PreconditionError, "--region #{wanted} was given, but the query is for #{query.region}, the " \
          "stack's env. Nothing was cached. Run `ruby-cdk lookup` again without --region, or with " \
          "--region #{query.region} only."
      end

      # The tags of a query, as the adapter takes them: "tag.<Name>" back to
      # a tag name.
      def self.query_tags(query)
        query.args.select { |name, _| name.start_with?("tag.") }
          .to_h { |name, value| [ name.delete_prefix("tag."), value ] }
      end

      # What the command did, and the synthesis that proves the answers are
      # read: one line per query for a person, one JSON object per query for
      # --json, nothing but the exit code for --quiet.
      def self.report(session, cache, answered, manifest)
        io = session.io
        if session.options.json
          answered.each do |key, entry|
            io.result(JSON.generate({ "key" => key, "where" => entry[:where], "answer" => entry[:answer] }))
          end
          return
        end
        return if session.options.quiet

        if answered.empty?
          io.say("Nothing to look up: every query the app makes has an answer in #{cache} already.")
        else
          answered.each do |key, entry|
            io.say("Answered #{key}")
            io.say("  #{entry[:where]}: #{describe_answer(entry)}")
          end
          io.say("Wrote #{answered.length} #{answered.length == 1 ? "answer" : "answers"} into #{cache}. " \
            "The file is part of the app: commit it, so two machines synthesize the same template.")
        end
        io.say("Successfully synthesized to #{File.expand_path(manifest.out_dir)}.")
      end

      # One line about what an answer holds. The value of a parameter is
      # deliberately not on the terminal: a String parameter may carry a
      # secret, and the cache file already holds the value for whoever may
      # read it.
      def self.describe_answer(entry)
        case entry[:query].provider
        when "vpc" then describe_vpc(entry[:answer])
        when "ssm" then describe_parameter(entry[:answer])
        end
      end

      def self.describe_vpc(answer)
        zones = answer["availability_zones"].length
        counts = answer["subnet_groups"].map do |group|
          "#{group["subnets"].length} #{group["type"]}"
        end.join(", ")
        details = [ "#{zones} #{zones == 1 ? "zone" : "zones"}", counts ].reject(&:empty?).join(", ")
        "#{answer["vpc_id"]} (#{answer["cidr"]}) in #{answer["region"]}: #{details}"
      end

      def self.describe_parameter(answer)
        "#{answer["name"]} (#{answer["type"]}) in #{answer["region"]}; its value is only in the cache file"
      end

      def self.silent?(session)
        session.options.quiet || session.options.json
      end

      # Exit 1. A query that was answered and still misses: the cache write
      # and the read disagree, which is a bug and not a state a person can
      # fix by running again.
      class AnsweredTwice < RubyCdk::PreconditionError
        def initialize(miss, written)
          super("The query #{miss.key} was answered into the cache and the app still misses it: " \
            "#{miss.where} asked again, #{written ? "and the answer written differs from the one read" : "and no answer was read"}. " \
            "Nothing more was cached. Report it as a bug in ruby-cdk.")
        end
      end
    end
  end
end
