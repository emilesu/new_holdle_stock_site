require "test_helper"
require "ostruct"

# 美股现金分红落库：Yahoo 拆股调整口径反算还原当年公告金额
class YahooDividendServiceTest < ActiveSupport::TestCase
  Service = DataSources::YahooDividendService

  setup do
    @stock = Stock.find_by(symbol: "AAPL", market: "US") ||
             Stock.create!(symbol: "AAPL", name: "苹果", market: "US", exchange: "NASDAQ")
    Service.http_client = build_client(
      "chart" => { "result" => [{
        "events" => {
          "dividends" => {
            "a" => { "date" => ts(2020, 1, 10), "amount" => 0.25 },   # 拆股前 → 应反算 ×4
            "b" => { "date" => ts(2021, 1, 10), "amount" => 0.205 }   # 拆股后 → 不变
          },
          "splits" => { "s" => { "date" => ts(2020, 6, 8), "numerator" => 4, "denominator" => 1 } }
        }
      }] }
    )
  end

  teardown { Service.http_client = nil }

  test "反算：拆股之前的分红按后续拆股比例还原，之后的保持原样" do
    result = Service.refresh(@stock)

    assert_equal 2, result[:total]

    before = @stock.stock_dividends.find_by(ex_date: Date.new(2020, 1, 10))
    assert_equal BigDecimal("1.0"), before.cash_per_share
    assert_equal "USD", before.currency
    assert before.note.present?

    after = @stock.stock_dividends.find_by(ex_date: Date.new(2021, 1, 10))
    assert_equal BigDecimal("0.205"), after.cash_per_share
    assert_nil after.note
  end

  private

  def ts(year, month, day)
    Time.utc(year, month, day).to_i
  end

  def build_client(body)
    client = Object.new
    client.define_singleton_method(:get) do |_url, &block|
      if block
        req = Object.new
        req.instance_variable_set(:@headers, {})
        req.instance_variable_set(:@options, ::OpenStruct.new)
        req.define_singleton_method(:headers) { @headers }
        req.define_singleton_method(:options) { @options }
        block.call(req)
      end
      response = Object.new
      response.define_singleton_method(:success?) { true }
      response.define_singleton_method(:status) { 200 }
      response.define_singleton_method(:body) { JSON.generate(body) }
      response
    end
    client
  end
end
