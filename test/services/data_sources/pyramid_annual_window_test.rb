require "test_helper"

module DataSources
  class PyramidAnnualWindowTest < ActiveSupport::TestCase
    def create_stock(symbol, market)
      Stock.create!(symbol: symbol, name: "Synthetic window fixture", market: market,
                    exchange: {"CN"=>"SH", "HK"=>"HK", "US"=>"NYSE"}.fetch(market),
                    status: "listed", sector: "科技", industry: "电子")
    end

    def add_annual(stock, year, report_date: Date.new(year, 12, 31), disclosed_at: nil,
                   type: "#{stock.market}_ANNUAL", report_status: "pending", complete: true)
      r = FinancialReport.create!(stock: stock, market: stock.market, report_type: type,
                                  period_type: "annual", report_date: report_date, status: report_status)
      shared = { stock: stock, financial_report: r, market: stock.market,
                 report_date: report_date, period_type: "annual" }
      FinancialIndicator.create!(**shared, roe_avg: 20 + year - 2021, gross_margin: 40,
                                 net_sales_rate: 18, asset_liab_ratio: 35, disclosed_at: disclosed_at,
                                 basic_eps: 2, unlevered_roe: 19, unlevered_roe_flag: 0)
      IncomeStatement.create!(**shared, total_revenue: 100_000_000 + (year - 2021) * 10_000_000,
                              net_income_to_shareholders: 20_000_000 + (year - 2021) * 2_000_000)
      BalanceSheet.create!(**shared, total_assets: 200_000_000, total_equity: 100_000_000,
                           parent_equity: 100_000_000, cash_and_cash_equivalents: 70_000_000)
      CashFlow.create!(**shared, operating_cash_flow: 30_000_000) if complete
      r
    end

    def setup
      @today = Date.new(2027, 1, 1)
    end

    def create_history(stock, years = 2021..2025)
      years.each { |y| add_annual(stock, y) }
    end

    def years(stock, today = @today)
      PyramidAnnualWindow.call(stock, today: today)
    end

    def legacy(stock, today = @today)
      stock.financial_years.select { |y| y.to_i >= today.year - 5 }.sort.last(5)
    end

    test "complete natural-year annual parent and children restore exactly one year across markets and clocks" do
      %w[CN HK US].each do |market|
        stock = create_stock("WIN_#{market}", market)
        create_history(stock)
        assert_equal (2021..2025).map(&:to_s), years(stock, Date.new(2026,12,31))
        assert_equal (2021..2025).map(&:to_s), years(stock), market
        assert_equal (2022..2025).map(&:to_s), legacy(stock)
      end
    end

    test "production scoring and frozen shadow score are stable across New Year on unchanged complete inputs" do
      stock = create_stock("WIN_SCORE", "CN")
      create_history(stock)
      before = shadow = nil
      travel_to(Time.zone.local(2026,12,31,20)) do
        result = StockPyramidService.call(stock)
        assert result[:success]
        before = result[:new_score]
        shadow = PyramidShadowService.call(stock)
      end
      travel_to(Time.zone.local(2027,1,1,8)) do
        result = StockPyramidService.call(stock.reload)
        assert result[:success]
        assert_equal before, result[:new_score]
        assert_equal shadow, PyramidShadowService.call(stock.reload)
        batch = StockPyramidBatchService.call(stock_ids: [stock.id])
        assert_equal 1, batch[:updated]
        assert_equal before, stock.reload.pyramid_total_score
      end
    end

    test "AM and AMPY captured annual source input rows retain the identical calculation across the clock rollover" do
      data = JSON.parse(File.read(Rails.root.join("test/fixtures/files/pyramid_window_source_sample.json")))
      data.fetch("stocks").each do |entry|
        stock = create_stock("WIN_#{entry.fetch("symbol")}", entry.fetch("market"))
        entry.fetch("rows").each do |row|
          report = FinancialReport.create!(stock: stock, market: stock.market, period_type: "annual",
                                           report_type: row.fetch("report_type"), report_date: row.fetch("date"),
                                           status: row.fetch("report_status"))
          common = { stock: stock, financial_report: report, market: stock.market,
                     period_type: "annual", report_date: report.report_date }
          { "indicator" => FinancialIndicator, "income" => IncomeStatement,
            "balance" => BalanceSheet, "cash" => CashFlow }.each do |key, model|
            model.create!(**common, **row.fetch("values").fetch(key).symbolize_keys)
          end
        end
        prior = nil
        travel_to(Time.zone.local(2026, 12, 31, 20)) do
          prior = StockPyramidService.send(:calculate_total_score, stock)
        end
        travel_to(Time.zone.local(2027, 1, 1, 8)) do
          assert_equal (2021..2025).map(&:to_s), years(stock.reload)
          assert_equal prior, StockPyramidService.send(:calculate_total_score, stock)
        end
      end
    end

    test "new annual rolls one year and a partial newer parent blocks restoration" do
      stock = create_stock("WIN_ROLL", "CN")
      create_history(stock)
      parent = FinancialReport.create!(stock: stock, market: "CN", report_type: "CN_ANNUAL",
                                        period_type: "annual", report_date: Date.new(2026,12,31))
      assert_equal legacy(stock.reload), years(stock)
      parent.delete
      add_annual(stock, 2026, disclosed_at: Date.new(2027,3,2))
      assert_equal (2022..2026).map(&:to_s), years(stock.reload, Date.new(2027,3,2))
    end

    test "real older internal gap, short listing history, and stale last annual preserve legacy window" do
      [[2020,2021,2022,2024,2025], [2023,2024,2025], [2020,2021,2022,2023,2024]].each_with_index do |ys,i|
        stock = create_stock("WIN_GAP#{i}", "CN")
        create_history(stock, ys)
        assert_equal legacy(stock), years(stock)
      end
    end

    test "non-natural fiscal year and duplicate year parents or indicators never choose one" do
      %w[US HK].each do |market|
        stock = create_stock("WIN_FY#{market}", market)
        (2021..2025).each { |y| add_annual(stock, y, report_date: Date.new(y, market == "US" ? 9 : 3, 27)) }
        assert_equal legacy(stock), years(stock)
      end
      stock = create_stock("WIN_DUP", "US")
      create_history(stock)
      add_annual(stock, 2025, report_date: Date.new(2025,9,27))
      assert_equal legacy(stock.reload), years(stock)
    end

    test "linked actual rows and identity must be complete and consistent" do
      stock = create_stock("WIN_MISSING", "CN")
      (2021..2025).each { |y| add_annual(stock, y, complete: y != 2023) }
      assert_equal legacy(stock), years(stock)
      stock = create_stock("WIN_TYPE", "US")
      (2021..2025).each { |y| add_annual(stock, y, type: y == 2023 ? "US_WRONG" : "US_ANNUAL") }
      assert_equal legacy(stock), years(stock)
      stock = create_stock("WIN_PARENT", "HK")
      create_history(stock)
      stock.financial_reports.find_by(report_date: Date.new(2023,12,31)).income_statements.first.update_columns(market: "US")
      assert_equal legacy(stock.reload), years(stock)
    end

    test "future and impossible disclosure and explicit known next published period preserve legacy" do
      stock = create_stock("WIN_FUTURE", "US")
      create_history(stock)
      add_annual(stock, 2027)
      assert_equal legacy(stock.reload), years(stock)
      stock = create_stock("WIN_DISC", "CN")
      create_history(stock)
      i = stock.financial_indicators.find_by(report_date: Date.new(2025,12,31))
      i.update_columns(disclosed_at: Date.new(2027,3,1))
      assert_equal legacy(stock.reload), years(stock)
      i.update_columns(disclosed_at: Date.new(1900,1,1))
      assert_equal legacy(stock.reload), years(stock)
      i.update_columns(disclosed_at: nil)
      assert_equal (2021..2025).map(&:to_s), years(stock.reload)
      QualityProfile.create!(stock: stock, period: "2026年报", title: "Synthetic future published period",
                             markdown: "test", status: "published", current_version_no: 1, published_version_no: 1)
      assert_equal legacy(stock.reload), years(stock)
    end

    test "ordinary partial preload and full preload match non-preloaded selection; stale preload does not restore" do
      stock = create_stock("WIN_PRELOAD", "US")
      create_history(stock)
      expected = years(stock)
      stock = Stock.find(stock.id)
      Stock.preload_pyramid_financials([stock])
      assert_equal expected, years(stock)
      stock.preloaded_balance_sheets = stock.balance_sheets.to_a
      stock.preloaded_cash_flows = stock.cash_flows.to_a
      assert_equal expected, years(stock)
      stock.preloaded_financial_indicators.first.roe_avg += 1
      assert_equal legacy(stock), years(stock)
    end
  end
end
