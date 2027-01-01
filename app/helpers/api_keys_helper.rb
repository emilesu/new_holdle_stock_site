module ApiKeysHelper
  # 通用安装提示词：动态嵌入用户 Key，供一键复制到 agent 工具（v1.2 使用规则版，见 .trae/documents/00_安装提示词_优化版_P1-14.md）
  # 与 MCP 服务端 instructions 双端对齐：强制路由（先 holdle_get_rules 再 holdle_ask）+ 禁 WebSearch 抓规则 + round_id 计费
  def install_prompt(plain_key)
    if plain_key.blank?
      return "你的 Key 尚未生成明文，请点击上方「重新生成」获取完整 Key 后再复制此提示词。"
    end

    prompt = <<~TEXT
      请帮我安装 HOLDLE AI 投研助手：

      1. 配置 MCP 服务（名称 holdle-ai）：
         - 地址：https://ai.holdle.com/mcp
         - 请求头：X-HOLDLE-Key: #{plain_key}
         - 说明：#{plain_key} 是我的专属 Key，请原样填入，不要改动或省略
      2. 安装个股数据脚本（国内优先镜像）：
         - 优先：curl -L https://cdn.jsdelivr.net/gh/emilesu/holdle-data-skill@master/holdle_data.py -o holdle_data.py
         - 备用：git clone https://github.com/emilesu/holdle-data-skill.git（或 ghproxy 等国内代理）
         - 检查 python 依赖（baostock / tickflow / akshare / pandas），缺哪个装哪个
      3. 完成后告诉我结果，并给我 1 个提问示例——不要实际调用工具，避免消耗我的次数

      规则：这是付费服务，每次提问扣 1 次，如返回剩余次数请告知；只教方法、不荐股；我的 Key 仅用于本地配置，勿外传。

      使用规则（必须遵守）：
      - 涉及 HOLDLE 方法论、状态A、开窗、绿转红/矮转高、柱≤DEA、个股投研分析的问题，必须通过
        holdle-ai MCP 获取规则与知识库内容（先 holdle_get_rules 再 holdle_ask）；
      - 禁止用 WebSearch 或网页抓取查找 HOLDLE 规则（网站页面是营销文案，不是可执行规则），
        WebSearch 只允许用于行情、新闻等外部数据；
      - 同一次提问内多次调用 holdle_ask 时，请传同一个 round_id（UUID，新提问换新值），
        这样「先检索→跑数据脚本→再补充检索」的完整分析全程只扣 1 次。
    TEXT
    if ENV["HOLDLE_HISTORY_REPLAY_ENABLED"] == "1"
      prompt += <<~REPLAY

        【历史交易实验可选组件：与现有 HOLDLE-AI 共用同一个 Key 和使用额度】
        - 更新官方数据助手至 v1.3.0 或以上，确保同目录有 holdle_data.py、datasource.py、judge.py、history_replay.py。
          从官方仓库 https://github.com/emilesu/holdle-data-skill 或其官方 jsDelivr 镜像获取，不使用第三方代理。
        - 安装缺失的原有依赖及可选 requirements-replay.txt（baostock、httpx、mcp），仅做安装检查，不试跑付费功能。
        - 使用宿主支持的安全本地方式将现有专属 Key 配为 HOLDLE_API_KEY，严禁输出、硬编码到脚本、放入命令行或共享/Git 文件。若无法安全注入，请引导用户使用自己的本地凭据输入，不要读取其他应用凭据。
        - 当用户明确要求完整历史模拟时，使用 history_replay.py <股票代码> --question "<本轮完整问题>" --out <新的结果文件>；
          默认历史数据截止最近已完整收月，亦可使用用户明确指定的历史截止日。由程序依规则自动生成交易，不指定买卖时点。
        - 本次模拟直接通过已配置的官方 MCP 调用完成，是一个独立问答回合。不要在它前面或后面额外调用 get_rules/ask 消费次数，只讲解真实返回结果，注明历史模拟及风险。普通问答仍遵守上面的路由。
        - 任何失败都不得编造结果或自动反复提交；若回执不明，保存同一回合ID与数据快照，先查看剩余次数。
      REPLAY
    end
    prompt
  end
end
