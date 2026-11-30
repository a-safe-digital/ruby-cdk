# frozen_string_literal: true

module RubyCdk
  module Diff
    # One security group rule, ingress or egress, the CDK's SecurityGroupRule
    # (cloudformation-diff, lib/network/security-group-rule.ts at
    # f7c9dca95f440a076c2abd61b66b984624b8548e): the group it opens a hole in,
    # the protocol and the port range, and the peer the hole lets through -- an
    # IP range, another security group, or a prefix list. Two rules are the
    # same when all of that is the same (security-group-rule.ts:50-56), which
    # is how the security view tells an added rule from one that was already
    # deployed; the direction takes part too, where the CDK keeps two
    # collections apart.
    SecurityGroupRule = Data.define(:direction, :group_id, :ip_protocol, :from_port, :to_port, :peer) do
      # True when the two rules open the same hole in the same group, on the
      # same side.
      def equal?(other)
        other.is_a?(SecurityGroupRule) && self == other
      end

      # The protocol cell of the security group table, the CDK's
      # describeProtocol (security-group-rule.ts:58-72): "Everything" for all
      # protocols, "All TCP" for the whole range of one, the port or the range
      # otherwise.
      def describe_protocol
        return "Everything" if ip_protocol == "-1"

        protocol = ip_protocol.upcase
        return "All #{protocol}" if from_port == -1
        return "#{protocol} #{from_port}" if from_port == to_port

        "#{protocol} #{from_port}-#{to_port}"
      end

      # The peer cell, the CDK's describePeer (security-group-rule.ts:74-91):
      # everyone for the open ranges, the range, the group or the list
      # otherwise, and "?" where the rule names no peer.
      def describe_peer
        case peer&.fetch("kind", nil)
        when "cidr-ip"
          return "Everyone (IPv4)" if peer["ip"] == "0.0.0.0/0"
          return "Everyone (IPv6)" if peer["ip"] == "::/0"

          peer["ip"].to_s
        when "security-group" then peer["security_group_id"].to_s
        when "prefix-list" then peer["prefix_list_id"].to_s
        else "?"
        end
      end

      # The machine-readable rule (--json).
      def to_h
        {
          "direction" => direction.to_s,
          "group_id" => group_id,
          "ip_protocol" => ip_protocol,
          "from_port" => from_port,
          "to_port" => to_port,
          "peer" => peer
        }
      end

      # The rule a template carries, rendered: the group named on the rule, or
      # the group the inline list sits on (the CDK's constructor,
      # security-group-rule.ts:30-48, whose groupRef the inline rules get).
      def self.read(rendered, direction, group_ref: nil)
        protocol = rendered["IpProtocol"]
        new(
          direction: direction,
          group_id: rendered["GroupId"] || group_ref || "*unknown*",
          ip_protocol: protocol.nil? || protocol.to_s.empty? ? "*unknown*" : protocol.to_s,
          from_port: rendered["FromPort"],
          to_port: rendered["ToPort"],
          peer: peer_of(rendered)
        )
      end

      # The peer keys in the order the CDK's findFirst tries them
      # (security-group-rule.ts:36-47): an IP range, then a security group,
      # then a prefix list, first key present winning.
      def self.peer_of(rendered)
        if (key = %w[CidrIp CidrIpv6].find { |candidate| rendered.key?(candidate) })
          return { "kind" => "cidr-ip", "ip" => rendered[key] }
        end
        if (key = %w[DestinationSecurityGroupId SourceSecurityGroupId].find { |candidate| rendered.key?(candidate) })
          return { "kind" => "security-group", "security_group_id" => rendered[key] }
        end
        return { "kind" => "prefix-list", "prefix_list_id" => rendered[key] } if (key = %w[DestinationPrefixListId SourcePrefixListId].find { |candidate| rendered.key?(candidate) })

        nil
      end
    end
  end
end
