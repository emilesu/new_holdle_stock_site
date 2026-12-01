require "test_helper"

# 东财分红送转明细：解析口径（每 10 股→每股、跳过未实施、同日去重）与分页兜底
class EastMoneyDividendServiceTest < ActiveSupport::TestCase
  Service = DataSources::EastMoneyDividendService

  setup { Service.http_client = nil }
  teardown { Service.http_client = nil }

  test "解析：跳过未实施记录、每 10 股折算为每股、同日去重" do
    Service.http_client = build_client(
      1 => { "result" => { "pages" => 1, "data" => [
        { "EX_DIVIDEND_DATE" => "2024-06-07", "PRETAX_BONUS_RMB" => 1.7, "BONUS_IT_RATIO" => 4 },
        { "EX_DIVIDEND_DATE" => nil, "PRETAX_BONUS_RMB" => 2.5 },
        { "EX_DIVIDEND_DATE" => "2024-06-07", "PRETAX_BONUS_RMB" => 1.7 }
      ] } }
    )

    events = Service.fetch("SH600803")

    assert_equal 1, events.size
    assert_equal Date.new(2024, 6, 7), events.first[:date]
    assert_equal BigDecimal("0.17"), events.first[:cash]
    assert_equal BigDecimal("0.4"), events.first[:share_ratio]
  end

  test "分页：pages>1 时补抓后续页" do
    Service.http_client = build_client(
      1 => { "result" => { "pages" => 2, "data" => [{ "EX_DIVIDEND_DATE" => "2024-06-07", "PRETAX_BONUS_RMB" => 1.7 }] } },
      2 => { "result" => { "pages" => 2, "data" => [{ "EX_DIVIDEND_DATE" => "2023-07-11", "PRETAX_BONUS_RMB" => 5.1 }] } }
    )

    events = Service.fetch("SH600803")

    assert_equal [Date.new(2023, 7, 11), Date.new(2024, 6, 7)], events.map { |event| event[:date] }
  end

  test "抓取失败返回 nil，与「无事件」的空数组区分" do
    Service.http_client = build_client({})

    assert_nil Service.fetch("SH600803")
  end

  private

  def build_client(pages)
    client = Object.new
    client.define_singleton_method(:get) do |url, *_args|
      page = url[/pageNumber=(\d+)/, 1].to_i
      body = pages[page] && JSON.generate(pages[page])
      response = Object.new
      response.define_singleton_method(:success?) { !body.nil? }
      response.define_singleton_method(:status) { body.nil? ? 404 : 200 }
      response.define_singleton_method(:body) { body }
      response
    end
    client
  end
end
