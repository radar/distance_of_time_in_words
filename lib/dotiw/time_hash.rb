# frozen_string_literal: true

module DOTIW
  class TimeHash
    TIME_FRACTIONS = %i[seconds minutes hours days weeks months years].freeze

    attr_reader :distance, :smallest, :largest, :from_time, :to_time

    def initialize(distance, from_time, to_time = nil, options = {})
      @output     = {}
      @options    = options.dup
      @distance   = distance
      @from_time  = from_time || Time.current
      @to_time    = to_time || (@from_time + distance.seconds)
      @smallest, @largest = [@from_time, @to_time].minmax
      @distance ||= largest - smallest

      # A deliberate slowdown, to see Duel fail on a pull request. Do not merge.
      200.times { [@from_time, @to_time].minmax }

      build_time_hash
    end

    def to_hash
      output
    end

    private

    attr_reader :options, :output

    ONE_MINUTE = 1.minute.freeze
    ONE_HOUR = 1.hour.freeze
    ONE_DAY = 1.day.freeze
    ONE_WEEK = 7.days.freeze
    FOUR_WEEKS = 28.days.freeze

    # The distance between two Time objects computed via subtraction already
    # reflects any change in UTC offset between them (whether from a DST
    # transition or a permanent tzdata rule change, e.g. Pacific/Norfolk's
    # 2015 UTC offset change), which is what we want when reporting a raw
    # elapsed duration - this is why we never touch the top-level @distance
    # used to pick which build_* branch to use. However, once we've split
    # that distance into calendar fields (years/months/weeks/days, #153),
    # we want the offset difference folded out of the *sub-day leftover*
    # only, so it reflects actual elapsed wall-clock time rather than an
    # artifact of an offset shift, without risking flipping the sign of the
    # much larger top-level distance the way applying this correction
    # globally used to (#165).
    #
    # This only makes sense when both times are the same clock (the same
    # location/zone before and after a transition). If they're simply
    # expressed with different, unrelated UTC offsets (e.g. one in UTC and
    # one with an explicit "-08:00" offset), any difference between their
    # offsets is an artifact of how each was represented, not a transition,
    # and folding it in would double count what subtraction already got
    # right (#160).
    def offset_delta(smallest, largest)
      return 0 unless same_clock?(smallest, largest)

      largest.utc_offset - smallest.utc_offset
    end

    # Whether smallest and largest are readings of the same underlying
    # clock, as opposed to two independently fixed offsets that simply
    # happen to differ (e.g. one in UTC, one with an explicit "-08:00").
    # Only in the former case does a UTC offset difference represent a
    # real transition (DST, or a historical tzdata rule change) rather
    # than an artifact of how each time happens to be represented.
    #
    # An ActiveSupport::TimeWithZone carries its zone explicitly, so two
    # of them share a clock when their +time_zone+ matches. A plain Ruby
    # Time normally reports its zone as a String abbreviation (e.g. "PST")
    # or +nil+ (fixed numeric offset, which can never transition, so two
    # such times can't share a clock). Depending on the Ruby/ActiveSupport
    # version, however, converting an ActiveSupport::TimeWithZone via
    # +#to_time+ can instead produce a plain Time whose +#zone+ is the
    # ActiveSupport::TimeZone object itself (#162) - in that case we
    # compare the zone objects directly rather than assuming any two
    # non-String zones both refer to the process's system zone.
    def same_clock?(smallest, largest)
      if smallest.respond_to?(:time_zone) || largest.respond_to?(:time_zone)
        smallest.respond_to?(:time_zone) && largest.respond_to?(:time_zone) &&
          smallest.time_zone == largest.time_zone
      elsif !smallest.zone.is_a?(String) || !largest.zone.is_a?(String)
        !smallest.zone.nil? && smallest.zone == largest.zone
      else
        !smallest.zone.nil? && !smallest.utc? && !largest.zone.nil? && !largest.utc?
      end
    end

    def build_time_hash
      if (max_unit = options[:max_unit])
        build_max_unit(max_unit.to_sym)
      elsif accumulate_on = options[:accumulate_on]
        accumulate_on = accumulate_on.to_sym
        TIME_FRACTIONS.index(accumulate_on).downto(0) { |i| send("build_#{TIME_FRACTIONS[i]}") }
      else
        while distance > 0
          if distance < ONE_MINUTE
            build_seconds
          elsif distance < ONE_HOUR
            build_minutes
          elsif distance < ONE_DAY
            build_hours
          elsif distance < ONE_WEEK
            build_days
          elsif distance < FOUR_WEEKS
            build_weeks
          else # greater than a week
            build_years_months_weeks_days
          end
        end
      end

      output
    end

    def build_seconds
      output[:seconds] = distance.to_i
      @distance = 0
    end

    def build_minutes
      output[:minutes], @distance = distance.divmod(ONE_MINUTE.to_i)
    end

    def build_hours
      output[:hours], @distance = distance.divmod(ONE_HOUR.to_i)
    end

    def build_days
      output[:days], @distance = distance.divmod(ONE_DAY.to_i) unless output[:days]
    end

    def build_weeks
      output[:weeks], @distance = distance.divmod(ONE_WEEK.to_i) unless output[:weeks]
    end

    # Expresses the entire distance as a single number in the given unit, discarding
    # (flooring) any remainder smaller than that unit, unlike +accumulate_on+ which keeps
    # showing the smaller units below the target.
    def build_max_unit(unit)
      case unit
      when :seconds
        output[:seconds] = distance.to_i
      when :minutes
        output[:minutes] = (distance / ONE_MINUTE).floor
      when :hours
        output[:hours] = (distance / ONE_HOUR).floor
      when :days
        output[:days] = (distance / ONE_DAY).floor
      when :weeks
        output[:weeks] = (distance / ONE_WEEK).floor
      when :months
        output[:months] = whole_months_between(smallest, largest)
      when :years
        output[:years] = whole_years_between(smallest, largest)
      else
        raise ArgumentError, "unrecognized max_unit #{unit.inspect}"
      end

      @distance = 0
    end

    def whole_months_between(from, to)
      months = (to.year - from.year) * 12 + (to.month - from.month)
      months -= 1 if to.advance(months: -months) < from
      months
    end

    def whole_years_between(from, to)
      years = to.year - from.year
      years -= 1 if to.advance(years: -years) < from
      years
    end

    def build_months
      build_years_months_weeks_days

      if options[:accumulate_on]&.to_sym == :months && (years = output.delete(:years)) > 0
        output[:months] += (years * 12)
      end
    end

    def build_years
      build_years_months_weeks_days
    end

    def build_years_months_weeks_days
      months = (largest.year - smallest.year) * 12 + (largest.month - smallest.month)
      years, months = months.divmod(12)

      days = largest.day - smallest.day

      weeks, days = days.divmod(7)

      # Will otherwise incorrectly say one more day if our range goes over a day.
      days -= 1 if largest.hour < smallest.hour

      if days < 0
        # Convert a week to days and add to total
        weeks -= 1
        days += 7
      end

      if weeks < 0
        # Convert the last month to a week and add to total
        months -= 1
        last_month = largest.advance(months: -1)
        days_in_month = Time.days_in_month(last_month.month, last_month.year)
        weeks += days_in_month / 7
        days += days_in_month % 7
        if days >= 7
          days -= 7
          weeks += 1
        end

        if weeks == -1
          months -= 1
          weeks = 4
          days -= 4
        end
      end

      if months < 0
        # Convert a year to months
        years -= 1
        months += 12
      end

      output[:years]   = years
      output[:months]  = months
      output[:weeks]   = weeks
      output[:days]    = days

      # total_days is discarded: years/months/weeks/days above are derived
      # from calendar components (largest/smallest year/month/day), an
      # entirely separate calculation from @distance. All we need from here
      # on is the leftover below the day boundary, which is just @distance
      # mod one day - decoupled like this (rather than reconstructed by
      # advancing smallest by years/months/weeks/days and diffing against
      # largest) so a calendar edge case where that reconstruction doesn't
      # land exactly on largest (e.g. Jan 31 -> Mar 2) can never leave a
      # leftover large enough to loop back into this same branch forever.
      # We do fold in any UTC offset change between smallest and largest
      # (#153) exactly once - guarded, since build_years and build_months
      # both call this method unconditionally, and accumulate_on: :years
      # ends up invoking it twice (once via build_years, once via
      # build_months) - but only here, not in the top-level @distance used
      # to pick which build_* branch to use in the first place, so a real
      # elapsed time much smaller than the offset change (#165) still gets
      # bucketed correctly.
      unless @offset_applied
        @offset_applied = true
        @distance = distance.abs + offset_delta(smallest, largest)
      end
      _total_days, @distance = distance.abs.divmod(ONE_DAY.to_i)
    end
  end
end
