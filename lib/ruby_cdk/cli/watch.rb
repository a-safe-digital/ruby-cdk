# frozen_string_literal: true

require_relative "failure"
require_relative "selection"

module RubyCdk
  module Cli
    # `watch`: the CDK's development loop. One synthesis and deploy up front,
    # then the watched files are polled, and every change to one of them
    # synthesizes and deploys again, hotswapping by default, until the process
    # is interrupted.
    #
    # The loop is the CDK's watch (packages/aws-cdk/lib/cli/cdk-toolkit.ts:828-903
    # and packages/@aws-cdk/toolkit-lib/lib/toolkit/toolkit.ts:1283-1467 in
    # aws-cdk-cli at f7c9dca95f440a076c2abd61b66b984624b8548e), read at that
    # commit. Two properties of it decide everything here:
    #
    # - The CDK's watcher is chokidar, a native file watcher. This one polls:
    #   no process is started and no external watcher is started (architecture
    #   section 8). The files are polled through their mtimes -- a change, an
    #   appearance and a disappearance are all a difference between two
    #   snapshots -- every --interval seconds. The CDK takes no interval: its
    #   watcher is event driven, and this flag is this tool's own, for the
    #   polling that the law above asks for.
    # - A failure of one deployment, and a synthesis that fails because the app
    #   file is broken mid-edit, are reported and watched through, the way the
    #   CDK's invokeSafe reports and watches through (toolkit.ts:1384-1396).
    #   Only the startup synthesis and the checks before it are fatal.
    #
    # What is watched is this tool's own derivation, because there is no
    # cdk.json here to carry the CDK's include and exclude globs: the app file,
    # and every asset source directory the manifest records, the synthesis out
    # directory and hidden files left out -- the two exclusions the CDK always
    # adds itself (toolkit.ts:1335, 1338).
    class Watch
      # The CDK's wording, read at the commit above: the first deployment
      # (cdk-toolkit.ts:883) and the queued deployment for changes that arrived
      # during one (856). The inner command is this tool's.
      TRIGGER = "Triggering initial 'ruby-cdk deploy'"
      QUEUE = "Detected file changes during deployment. Invoking 'ruby-cdk deploy' again"

      # One poll per interval. sleep is called with the seconds; a test hands
      # a callable that counts, and makes its scripted changes there, so that
      # no test waits. stop_after is the number of polls after the first
      # deployment before the loop ends -- the CDK's loop runs until the
      # process is interrupted, and only a test ends this one.
      def self.run(session, names, sleep: nil, stop_after: nil)
        new(session, names, sleep:, stop_after:).run
      end

      def initialize(session, names, sleep:, stop_after:)
        @session = session
        @names = names
        @sleep = sleep || ->(seconds) { Kernel.sleep(seconds) }
        @stop_after = stop_after
        @polled = 0
        @roots = []
        @snapshot = {}
      end

      # The CDK's startup order (toolkit.ts:1313, 1344-1351, cdk-toolkit.ts:883):
      # the synthesis and the checks first -- a usage error never starts a
      # watch -- then the lines about what is observed, then the first deploy.
      def run
        @deploy_options = session.watch_deploy_options
        interval
        manifest = session.manifest
        session.say_synthesis_time
        entries = order(manifest)
        observe(manifest)
        warn_hotswap
        session.io.say(TRIGGER)
        deploy_phase(entries, manifest)
        watch
        Cli::SUCCESS
      end

      private

      attr_reader :session

      # The watched set: the app file, which every iteration re-reads, and the
      # asset source directories, which a synthesis that added one adds here
      # too. Each line is the CDK's own (cdk-toolkit.ts:891), for the one file
      # and for each directory.
      def observe(manifest)
        @app_path = File.expand_path(session.options.app.to_s)
        @out_dir = File.expand_path(manifest.out_dir)
        refresh_roots
        io = session.io
        io.say("'watch' is observing the file '#{@app_path}' for changes")
        @roots.each { |root| io.say("'watch' is observing directory '#{root}' for changes") }
        io.debug("'watch' leaves the synthesis directory #{@out_dir} and hidden files out")
        @snapshot = snapshot_of
      end

      # The roots a fresh synthesis asks for. Says what arrived, for --verbose,
      # when a re-synthesis recorded an asset the last one did not have.
      def refresh_roots
        roots = session.stacks.flat_map { |stack| stack.asset.records.map(&:source_path) }.uniq.sort
        return if roots == @roots

        unless @roots.empty?
          added = roots - @roots
          session.io.debug("'watch' now observes #{added.length} new asset director#{added.length == 1 ? "y" : "ies"}")
        end
        @roots = roots
      end

      def snapshot_of
        files = {}
        record(files, @app_path)
        @roots.each { |root| walk(root, files) }
        files
      end

      # A file that is gone is not in the snapshot at all: its absence is the
      # disappearance the next poll reports, never a nil mtime to compare.
      def record(files, path)
        mtime = mtime_of(path)
        files[path] = mtime if mtime
      end

      # Every file under a watched directory, hidden files and the synthesis
      # directory left out, as the CDK's watch leaves its own out
      # (toolkit.ts:1335, 1338). The walk is tolerant: a file gone before its
      # stat, a directory that cannot be entered -- none of it is in this
      # snapshot, and the next poll answers what it is by then.
      def walk(directory, files)
        Dir.children(directory).sort.each do |name|
          next if name.start_with?(".")

          path = File.join(directory, name)
          next if path == @out_dir || path.start_with?("#{@out_dir}#{File::SEPARATOR}")

          if File.directory?(path)
            walk(path, files)
          else
            record(files, path)
          end
        end
      rescue Errno::ENOENT, Errno::EACCES
        nil
      end

      def mtime_of(path)
        File.mtime(path)
      rescue Errno::ENOENT
        nil
      end

      # The CDK's change events (chokidar's add, change and unlink, the types
      # its line at cdk-toolkit.ts:893 names): an appearance, an mtime that
      # moved, a disappearance. Sorted by path, so one poll's lines are always
      # in the same order.
      def changes_between(before, after)
        changes = []
        (after.keys - before.keys).each { |path| changes << [ path, "add" ] }
        (before.keys - after.keys).each { |path| changes << [ path, "unlink" ] }
        (before.keys & after.keys).each do |path|
          changes << [ path, "change" ] if before[path] != after[path]
        end
        changes.sort_by { |(path, _type)| path }
      end

      # The polling half of the loop: sleep, compare, and on any change one
      # whole batch -- fresh synthesis, one line per file that moved, deploy.
      # The CDK runs until its process is interrupted; stop_after ends this
      # loop where a test needs it to.
      def watch
        loop do
          break if @stop_after && @polled >= @stop_after

          @polled += 1
          @sleep.call(interval)
          changed = changes_between(@snapshot, snapshot_of)
          next if changed.empty?

          changed.each do |(path, type)|
            session.io.say("Detected change to '#{path}' (type: #{type}). Triggering 'ruby-cdk deploy'")
          end
          safe do
            batch = next_batch
            deploy_phase(batch.last, batch.first) if batch
          end
          @snapshot = snapshot_of
        end
      end

      # One deployment and the batch behind it: files that move while the
      # deploy runs are discovered against the snapshot taken between the
      # synthesis and the deploy, and queued the way the CDK queues them
      # (cdk-toolkit.ts:856) -- one more synthesis and deploy after this one
      # ends. The snapshot is taken where it is because the synthesis of this
      # batch already carried everything before it.
      def deploy_phase(entries, manifest)
        loop do
          before = snapshot_of
          safe { deploy(entries, manifest) }
          now = snapshot_of
          if changes_between(before, now).empty?
            @snapshot = now
            return
          end

          session.io.say(QUEUE)
          batch = next_batch
          return unless batch

          manifest = batch.first
          entries = batch.last
        end
      end

      # The next batch's synthesis and its stacks: nil when the app file is
      # broken mid-edit or the selection no longer holds. Reported, and the
      # batch ends, as the CDK's invokeSafe ends it (toolkit.ts:1384-1396).
      def next_batch
        manifest = session.reiterate
        session.say_synthesis_time
        refresh_roots
        [ manifest, order(manifest) ]
      rescue StandardError, ScriptError => e
        session.io.failure(e.is_a?(RubyCdk::Error) ? e.message : "#{e.class}: #{e.message}")
        nil
      end

      # One deploy of the entries, in dependency order, through the same
      # clients and engine the deploy command uses. Nothing here answers an
      # exit code: a deploy that fails is printed by the engine, and the loop
      # watches on, as the CDK's invokeDeployFromWatch does
      # (cdk-toolkit.ts:1546-1549).
      def deploy(entries, manifest)
        entries.each do |entry|
          stack = session.stack(entry.name)
          region = session.region_of(stack)
          clients = session.clients(region:)
          session.io.debug("#{entry.name}: region #{region}#{session.region_source(stack)}")

          identity = session.identity(clients)
          deployer = session.deployer(clients)
          published = Assets.publish(stack, store: clients.store, owner: identity.account)
          session.io.debug("#{entry.name}: assets #{published[:uploaded]} uploaded, #{published[:skipped]} already in the bucket")

          deployer.deploy(stack:, template: File.binread(File.join(manifest.out_dir, entry.template)),
            identity:, options: @deploy_options)
        end
      end

      # One invocation's failure is reported, never propagated, and the watch
      # goes on; the next change tries the whole batch again. This is the CDK's
      # invokeSafe (toolkit.ts:1384-1396), which reports with
      # formatErrorMessage -- the error's own words, as the engine's errors
      # carry them.
      def safe
        yield
      rescue StandardError, ScriptError => e
        session.io.failure(e.is_a?(RubyCdk::Error) ? e.message : "#{e.class}: #{e.message}")
      end

      # The two drift warnings, once per command, above the deploys, as the
      # deploy command prints them (section 9). The CDK prints them at every
      # hotswap deploy (toolkit.ts:825-829), which under its watch is every
      # iteration; here the command is the unit, as it is for deploy.
      def warn_hotswap
        return unless @deploy_options.hotswap || @deploy_options.hotswap_fallback

        Deploy::Hotswap::WARNINGS.each { |line| session.io.say(line) }
      end

      # The stacks of one batch, from the synthesis it carries: the selection
      # is asked again of the fresh app, so a stack the edit added and --all
      # covers joins the next deploy, and a selection that no longer holds is
      # reported with the batch, not with the watch.
      def order(manifest)
        selected = Selection.choose(session.stacks, names: @names, all: session.options.all, command: "watch")
        Selection.ordered(manifest.entries, selected: selected.map(&:stack_name), direction: :up,
          exclusively: session.options.exclusively)
      end

      # --interval, in seconds, checked like every other option before anything
      # runs. Not a flag of the CDK's: its watcher is event driven, and this is
      # the polling period the law of section 8 asks for.
      def interval
        @interval ||= begin
          value = session.options.interval
          unless value.is_a?(Numeric) && value.positive?
            raise Usage.new("--interval takes a positive number of seconds, not #{value.inspect}",
              next_step: "Run `ruby-cdk watch` again with --interval SECONDS, or without it for one second.")
          end

          value.to_f
        end
      end
    end
  end
end
