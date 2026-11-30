# frozen_string_literal: true

require_relative "../errors"

module RubyCdk
  module EC2
    # The IPv4 arithmetic behind the Vpc's automatic subdivision: the port of
    # aws-ec2/lib/network-util.ts, read at commit
    # c070afb54b9e4dbddd52a85a21077fe970354985, Apache-2.0. CidrBlock is the
    # CDK's CidrBlock (network-util.ts:242-372), NetworkBuilder its
    # NetworkBuilder (network-util.ts:157-235): a network is carved from the
    # front, one block at a time, and the subnet sizes the Vpc does not name
    # itself are the remaining space divided evenly.
    #
    # The refusals are the CDK's, in its words: an IP that is not four octets
    # of 0 to 255 (network-util.ts:32-39, "is not valid"), a mask outside /16
    # to /28 (network-util.ts:200-202, "is not a valid VPC CIDR range. VPCs
    # must be between /16 and /28 and the minimum subnet size is /28."), and
    # a carve that does not fit (network-util.ts:204-205, "exceeds remaining
    # space"). Where JavaScript's parseInt would read "1e2" as 1, the octet
    # check here is exact: the CDK's tolerance is the language's, not a rule.
    class CidrBlock
      # network-util.ts:12, InvalidCidrRangeError's message, over the mask.
      INVALID_RANGE_SUFFIX = " is not a valid VPC CIDR range. VPCs must be between /16 and /28 and the minimum subnet size is /28."

      attr_reader :mask, :cidr, :network_size

      # The number of addresses in a mask (network-util.ts:261-263).
      def self.netsize(mask)
        2**(32 - mask)
      end

      # "10.0.0.0/16" or (address as a number, mask). An address that is not
      # the beginning of its block is rounded down to it
      # (network-util.ts:296-306).
      def initialize(cidr_or_address, mask = nil)
        if mask.nil?
          raise UsageError, "#{cidr_or_address}#{INVALID_RANGE_SUFFIX}" unless cidr_or_address.is_a?(String) && cidr_or_address.include?("/")

          text, mask_text = cidr_or_address.split("/", 2)
          @mask = parse_mask(mask_text)
          @network_address = CidrBlock.ip_to_num(text) + CidrBlock.netsize(@mask) - 1
        else
          @mask = mask
          @network_address = cidr_or_address + CidrBlock.netsize(mask) - 1
        end
        @network_size = CidrBlock.netsize(@mask)
        @cidr = "#{min_ip}/#{@mask}"
      end

      # The number form of the first address (network-util.ts:342-345).
      def min_address
        remainder = @network_address % @network_size
        @network_address - remainder
      end

      # The number form of the last address (network-util.ts:351-354).
      def max_address
        min_address + @network_size - 1
      end

      def min_ip
        CidrBlock.num_to_ip(min_address)
      end

      def max_ip
        CidrBlock.num_to_ip(max_address)
      end

      # The next block of the same size (network-util.ts:360-362).
      def next_block
        CidrBlock.new(max_address + 1, @mask)
      end

      # "174.66.173.168" as a number (network-util.ts:55-66). An invalid
      # address is the CDK's refusal, in its words.
      def self.ip_to_num(ip_address)
        octets = ip_address.to_s.split(".")
        unless octets.length == 4 && octets.all? { |octet| valid_octet?(octet) }
          raise UsageError, "#{ip_address} is not valid"
        end

        octets.each_with_index.sum { |octet, i| Integer(octet, 10) * 256**(3 - i) }
      end

      # A number as "174.66.173.168" (network-util.ts:78-95).
      def self.num_to_ip(ip_num)
        address = (0..3).map { |i| (ip_num / 256**(3 - i)) % 256 }
        ip = address.join(".")
        raise UsageError, "#{ip} is not a valid IP Address" unless ip.split(".").all? { |octet| valid_octet?(octet) }

        ip
      end

      # network-util.ts:32-39: a whole number from 0 to 255. Where
      # JavaScript's parseInt reads "1e2" as 1, the check is exact.
      def self.valid_octet?(octet)
        /\A\d+\z/.match?(octet) && Integer(octet, 10) <= 255
      end
      private_class_method :valid_octet?

      def parse_mask(mask_text)
        unless /\A\d+\z/.match?(mask_text.to_s)
          raise UsageError, "the netmask after the slash must be a number, got #{mask_text.inspect}"
        end

        Integer(mask_text, 10)
      end
      private :parse_mask
    end

    # Carves subnets out of a network, from the front (network-util.ts:157-235).
    class NetworkBuilder
      attr_reader :network_cidr

      def initialize(cidr)
        @network_cidr = CidrBlock.new(cidr)
        @next_available_ip = @network_cidr.min_address
      end

      # One subnet of mask (network-util.ts:191-193).
      def add_subnet(mask)
        add_subnets(mask, 1).first
      end

      # count subnets of one mask, contiguous, in order
      # (network-util.ts:199-215). The mask has to be a subnet size, and the
      # carve has to fit: the refusals are the CDK's.
      def add_subnets(mask, count)
        unless mask.is_a?(Integer) && mask >= 16 && mask <= 28
          raise UsageError, "x.x.x.x/#{mask}#{CidrBlock::INVALID_RANGE_SUFFIX}"
        end

        max_ip = @next_available_ip + (CidrBlock.netsize(mask) * count)
        if @network_cidr.max_address < max_ip - 1
          raise UsageError, "#{count} of /#{mask} exceeds remaining space of #{@network_cidr.cidr}"
        end

        subnets = Array.new(count) do
          subnet = CidrBlock.new(@next_available_ip, mask)
          @next_available_ip = subnet.next_block.min_address
          subnet.cidr
        end
        subnets
      end

      # The largest mask that divides what is left into count even parts
      # (network-util.ts:230-234). For count zero there is nothing to divide,
      # and the caller allocates nothing.
      def mask_for_remaining_subnets(subnet_count)
        return nil if subnet_count.zero?

        remaining = @network_cidr.max_address - @next_available_ip + 1
        ips_per_subnet = (remaining.to_f / subnet_count).floor
        32 - Math.log2(ips_per_subnet).floor
      end
    end
  end
end
