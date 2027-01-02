module DataSources
  # Preserve the historic window everywhere except the verified calendar-year
  # rollover case: a complete previous five-year set must not lose one year
  # merely because the wall clock enters January before the next annual report.
  # This is current stored-data selection, NOT historical point-in-time evidence.
  class PyramidAnnualWindow
    REPORT_TYPES = {
      "CN" => "CN_ANNUAL", "HK" => "HK_ANNUAL", "US" => "US_ANNUAL"
    }.freeze
    CHILDREN = %i[financial_indicators income_statements balance_sheets cash_flows].freeze

    def self.call(stock, today: Date.current)
      new(stock, today).call
    end

    def initialize(stock, today)
      @stock = stock
      @today = today
    end

    def call
      years = @stock.financial_years
      legacy = years.select { |year| year.to_i >= @today.year - 5 }.sort.last(5)
      latest = @today.year - 2
      target = ((latest - 4)..latest).map(&:to_s)
      return legacy unless years.last == target.last && (target - years).empty?
      # Product-defined normal waiting period, not a legal filing deadline.
      # From July 1 onward absent next-year annuals keep the previous logic.
      return legacy if @today > Date.new(@today.year, 6, 30)
      return legacy unless complete_calendar_annuals?(target.map(&:to_i))

      target
    end

    private

    def complete_calendar_annuals?(years)
      report_type = REPORT_TYPES[@stock.market]
      return false unless report_type

      dates = years.map { |year| Date.new(year, 12, 31) }
      # An annual parent row for a newer year—even incomplete—or an unknown
      # date must not be disguised as "not yet published".
      reports = FinancialReport.uncached do
        @stock.financial_reports.where(period_type: "annual")
              .where("report_date IS NULL OR report_date >= ?", Date.new(years.first, 1, 1)).to_a
      end
      return false unless reports.size == dates.size && reports.map(&:report_date).sort_by { |d| d || Date.new(1, 1, 1) } == dates
      return false unless reports.all? do |r|
        r.stock_id == @stock.id && r.market == @stock.market &&
          r.report_type == report_type && r.status != "failed"
      end

      # Published archive of the next fiscal year but absent/incomplete annual
      # financial rows is a known inconsistency, not a benign calendar rollover.
      next_published = QualityProfile.uncached do
        @stock.quality_profiles.where(period: "#{@today.year - 1}年报")
              .where.not(published_version_no: nil).where.not(status: "withdrawn").exists?
      end
      return false if next_published

      reports_by_date = reports.index_by(&:report_date)
      CHILDREN.all? do |association|
        # A Rails association and its explicit preload can both be stale.
        # A scoped relation performs a fresh database read without resetting
        # those caches; verify the actual collection the scorer will consume.
        collection = @stock.public_send(association)
        table = collection.klass.table_name
        fresh = collection.klass.uncached do
          collection.where(period_type: "annual")
                    .where("#{table}.report_date IS NULL OR #{table}.report_date >= ?", Date.new(years.first, 1, 1)).to_a
        end
        next false unless matching_rows?(fresh, dates, reports_by_date, association)

        preloaded = @stock.public_send("preloaded_#{association}")
        consumed = relevant_annual_rows(preloaded.presence || collection, years.first)
        next false unless matching_rows?(consumed, dates, reports_by_date, association)
        next false unless consumed.sort_by(&:report_date).map(&:attributes) ==
                          fresh.sort_by(&:report_date).map(&:attributes)
        true
      end
    end

    def relevant_annual_rows(collection, first_year)
      collection.to_a.compact.select do |row|
        row.period_type == "annual" &&
          (row.report_date.nil? || row.report_date.year >= first_year)
      end
    end

    def matching_rows?(rows, dates, reports_by_date, association)
      return false unless rows.size == dates.size &&
                          rows.map(&:report_date).sort_by { |d| d || Date.new(1, 1, 1) } == dates

      rows.all? do |row|
        parent = reports_by_date[row.report_date]
        valid = parent && row.financial_report_id == parent.id &&
                row.stock_id == @stock.id && row.market == @stock.market &&
                row.report_type == parent.report_type
        if valid && association == :financial_indicators
          disclosed = row.disclosed_at
          valid = disclosed.nil? || (disclosed > row.report_date && disclosed <= @today)
        end
        valid
      end
    end
  end
end
