module ApiKeysHelper
  # Official public data assistant 1.3.0 release. Verified master at:
  # https://github.com/emilesu/holdle-data-skill/commit/da1d3fbb406e6f7fcb47593052524d13ffd53cc9
  DATA_SKILL_RELEASE_COMMIT = "da1d3fbb406e6f7fcb47593052524d13ffd53cc9".freeze
  FIRST_HOLDLE_LEARNING_QUESTION = "我刚开始学习 HOLDLE，请用一个简单例子解释为什么好公司也要等入场时机，以及什么是状态A。".freeze

  def first_holdle_learning_question
    FIRST_HOLDLE_LEARNING_QUESTION
  end

  # Never offer a truncated prefix, stale plaintext, or an inactive credential as
  # a usable installation prompt. Reading the page must not rotate any key.
  def installable_api_key_plaintext(key)
    return unless key.active?

    plain = key.key_plaintext
    return unless plain.is_a?(String) && plain.present? && Digest::SHA256.hexdigest(plain) == key.key_hash

    plain
  rescue ActiveRecord::Encryption::Errors::Decryption
    nil
  end

  # Shared by profile and existing successful-order landing; no billing operations.
  def install_prompt(plain_key)
    if plain_key.blank?
      return "本站尚未读取到完整 Key。若旧 Key 已配置，可能仍可继续使用；需要完整新 Key 时，请前往个人中心确认后重新生成。"
    end

    prompt = <<~TEXT
      请帮我安装 HOLDLE AI 投研助手（仅安装与检查，不实际提问）：

      1. 在我当前支持 MCP 的电脑端 AI 客户端中配置 MCP 服务：
         - 服务名称：holdle-ai
         - 地址：https://ai.holdle.com/mcp
         - 使用客户端支持的安全本地配置，设置请求头 X-HOLDLE-Key: #{plain_key}
         - 这是我的专属 Key。不要打印、复述、记录在日志或命令行、写入脚本、共享文件或 Git，也不要交给第三方代理。
           如无法安全配置，请停下来告诉我如何在本地手动输入，不要读取其他应用的凭据。
      2. 安装官方多文件数据助手（已验证发布版本 v1.3.0）：
         - 优先从完整官方仓库安装：git clone https://github.com/emilesu/holdle-data-skill.git holdle-data-skill
           在新目录核对 git rev-parse HEAD 与已验证提交 #{DATA_SKILL_RELEASE_COMMIT}，核对 version.json 为 1.3.0。
           若需要复现此版本，在新克隆目录 checkout --detach 该提交；不要覆盖用户已有的工程或自行降级已验证的更新版本。
         - 若无法访问 GitHub，可从同一固定提交的官方 jsDelivr 镜像下载完整必要文件：
           https://cdn.jsdelivr.net/gh/emilesu/holdle-data-skill@#{DATA_SKILL_RELEASE_COMMIT}/<文件名>
           至少包含 holdle_data.py、datasource.py、judge.py、requirements.txt、version.json、SKILL.md、README.md，放到同一目录。
           下载失败或文件不全就停止并说明，不要只下载主脚本、混用版本或使用其他不可信代理。
         - 按当前目录的 requirements.txt 在本地合适的 Python 运行环境（建议虚拟环境）安装依赖：
           python3 -m pip install -r requirements.txt（Windows 可按实际环境使用对应的 Python 命令）。
           不照搬旧 README 的依赖示例，不修改无关的全局环境。
      3. 仅核对安装结果：
         - 检查必要文件、version.json 和本地依赖（可执行 pip check、python3 -m py_compile holdle_data.py datasource.py judge.py）。
         - 客户端支持时，只做 MCP initialize / list_tools 检查连接，不调用 holdle_get_rules、holdle_ask 或任何计次工具，不执行实际行情或实验任务。
         - 告诉我已完成了哪些检查、还有哪些未通过，并给出一个可由我手动复制的提问示例。不要自行提问或试跑。

      使用规则（必须遵守）：
      - 安装检查不扣次数；仅在我主动提交 HOLDLE 问答时按账号现行计次。注册体验仍使用原有次数，会员按其现行权益长期使用；若工具返回剩余次数请如实告知。
      - 涉及 HOLDLE 方法论、状态A、开窗、绿转红/矮转高、柱≤DEA、个股投研分析的问题，必须通过
        holdle-ai MCP 获取规则与知识库内容（先 holdle_get_rules 再 holdle_ask）。
      - 禁止用 WebSearch 或网页抓取查找 HOLDLE 规则（网站页面不是可执行规则），WebSearch 只用于行情、新闻等外部数据。
      - 我每次主动提出一个新问题时生成一个新的 UUID；本轮所有普通 holdle_get_rules 和 holdle_ask 调用都明确传入同一个 round_id 和同一完整原始问题，
        「先查规则→检索→跑数据脚本→补充检索」属于同一问答回合，不另开新回合；新的实际问题才换 UUID。
      - 只教方法、辅助分析，不荐股、不预测或承诺收益。
    TEXT
    if ENV["HOLDLE_HISTORY_REPLAY_ENABLED"] == "1"
      prompt += <<~REPLAY

        【历史交易实验可选组件：与现有 HOLDLE-AI 共用同一个 Key 和使用额度】
        - 仅需要完整历史实验时，确保上述官方同一版本目录另有 history_replay.py、requirements-replay.txt（完整 git 克隆已包含；CDN方式按同一固定提交补齐）。
          不使用第三方代理、不混用文件版本。按当前 requirements-replay.txt 安装可选依赖（baostock、httpx、mcp），仅做安装检查，不试跑计次功能。
        - 使用宿主支持的安全本地方式将现有专属 Key 配为 HOLDLE_API_KEY，严禁输出、硬编码到脚本、放入命令行或共享/Git 文件。若无法安全注入，请引导用户使用自己的本地凭据输入，不要读取其他应用凭据。
        - 当用户明确要求完整历史模拟时，使用 python3 history_replay.py <股票代码> --question "<本轮完整问题>" --out <新的结果文件>；
          默认历史数据截止最近已完整收月，亦可使用用户明确指定的历史截止日。由程序依规则自动生成交易，不指定买卖时点。
        - 本次模拟直接通过已配置的官方 MCP 调用完成，是一个独立问答回合。不要在它前面或后面额外调用 get_rules/ask 消费次数，只讲解真实返回结果，注明历史模拟及风险。普通问答仍遵守上面的路由。
        - 任何失败都不得编造结果或自动反复提交；若回执不明，保存同一回合ID与数据快照，先查看剩余次数。
      REPLAY
    end
    prompt
  end
end
