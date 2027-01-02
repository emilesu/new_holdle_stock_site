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
      reports = @stock.financial_reports.where(period_type: "annual")
                      .where("report_date IS NULL OR report_date >= ?", Date.new(years.first, 1, 1)).to_a
      return false unless reports.size == dates.size && reports.map(&:report_date).sort_by { |d| d || Date.new(1, 1, 1) } == dates
      return false unless reports.all? do |r|
        r.stock_id == @stock.id && r.market == @stock.market &&
          r.report_type == report_type && r.status != "failed"
      end

      # Published archive of the next fiscal year but absent/incomplete annual
      # financial rows is a known inconsistency, not a benign calendar rollover.
      return false if @stock.quality_profiles.where(period: "#{@today.year - 1}年报")
                            .where.not(published_version_no: nil).where.not(status: "withdrawn").exists?

      reports_by_date = reports.index_by(&:report_date)
      CHILDREN.all? do |association|
        # Score assembly reads these same stock associations (or explicitly
        # preloaded collections). Check the real rows and preloaded selection.
        rows = relevant_annual_rows(@stock.public_send(association), years.first)
        next false unless matching_rows?(rows, dates, reports_by_date, association)
        preloaded = @stock.public_send("preloaded_#{association}")
        if preloaded.present?
          loaded_rows = relevant_annual_rows(preloaded, years.first)
          next false unless matching_rows?(loaded_rows, dates, reports_by_date, association)
          # The score must consume the same current factual records; stale or
          # partial preloads fall back to the unchanged historical selection.
          next false unless loaded_rows.sort_by(&:report_date).map(&:attributes) ==
                            rows.sort_by(&:report_date).map(&:attributes)
        end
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
                row.stock_id == @stock.id && row.market == @stock.market
        if valid && association == :financial_indicators
          disclosed = row.disclosed_at
          valid = disclosed.nil? || (disclosed >= row.report_date && disclosed <= @today)
        end
        valid
      end
    end
  end
end
