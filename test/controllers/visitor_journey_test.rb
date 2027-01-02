require "test_helper"

class VisitorJourneyTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "首页首屏直接通向 AI 教程及课程目录，课程作者信保留，锚点存在" do
    get root_path
    assert_response :success
    assert_select "section:first-of-type a[href=?]", ai_assistant_path, text: "了解 AI 投研助手"
    assert_select "section:first-of-type a[href=?]", courses_path(anchor: "course-directory"), text: "从免费课程开始"

    get courses_path
    assert_response :success
    assert_select "a[href='#course-directory']", text: "直接查看课程目录 ↓"
    assert_select "#course-directory", count: 1
    assert_includes response.body, "第 1–6 章基础课程免费开放"
  end

  test "未登录教程注册后直达个人中心安装区，已登录直接复制提示词" do
    get ai_assistant_path
    assert_response :success
    assert_select "a[href=?]", signup_install_path, text: "免费体验 AI（15 次）", count: 2
    assert_select "a[href='#install']", text: "查看安装方法 ↓"
    assert_select "#install", text: /Codex/

    sign_in users(:one)
    get ai_assistant_path
    assert_response :success
    assert_select "a[href=?]", profile_install_path, text: "去复制安装提示词", count: 2
    assert_select "a", text: "免费体验 AI（15 次）", count: 0

    get users_profile_path
    assert_response :success
    assert_select "#ai-install", count: 1
    assert_select "#ai-install a[href=?]", ai_assistant_path(anchor: "install")
  end

  test "仅已发布且公开的旧视频附件显示现行教程入口，原文不改" do
    legacy_article = Article.create!(id: 7, title: "旧教程配套文章", content: "原始步骤仍保留", is_published: true, access_level: 0)
    other_article = Article.create!(id: 9, title: "其他公开文章", content: "普通内容", is_published: true, access_level: 0)
    private_article = Article.create!(id: 8, title: "未公开附件", content: "仅会员内容", is_published: true, access_level: 2)

    get article_path(legacy_article)
    assert_response :success
    assert_select "aside", text: /现成的 HOLDLE-AI 助手/
    assert_includes response.body, "想搭自己的方法或数字大脑，继续照本文操作即可"
    assert_select "aside a[href=?]", signup_install_path, text: "免费体验 AI（15 次）"
    assert_includes response.body, "原始步骤仍保留"

    get article_path(other_article)
    assert_response :success
    assert_select "aside", text: /给跟着视频操作的新朋友/, count: 0

    sign_in users(:two)
    get article_path(private_article)
    assert_response :success
    assert_select "aside", text: /给跟着视频操作的新朋友/, count: 0
    legacy_article.update!(is_published: false)
    get article_path(legacy_article)
    assert_redirected_to articles_path
  end

  test "访客看到真实三级权益、免费体验入口与正常购买路径" do
    create_plans
    [join_path, plans_path].each do |path|
      get path
      assert_response :success
      assert_select "a[href=?]", signup_install_path, text: "免费体验 AI（15 次）"
      assert_select "a[href=?]", new_order_path(plan: "student_course")
      assert_select "a[href=?]", new_order_path(plan: "member_permanent")
      assert_includes response.body, "第 7 章进阶课程"
      assert_includes response.body, "金字塔完整榜单"
      assert_includes response.body, "与访客共用 15 次"
      assert_includes response.body, "企业质量档案"
      assert_includes response.body, "开窗观察"
      assert_includes response.body, "¥268"
      assert_includes response.body, "¥398"
      assert_includes response.body, "KMR 图表不是会员专属"
    end
  end

  test "已登录学员仅有补差购买入口且不重复购买学员权益" do
    create_plans
    student = users(:one)
    student.update_columns(role: "student")
    sign_in student
    [join_path, plans_path].each do |path|
      get path
      assert_response :success
      assert_select "a[href=?]", new_order_path(plan: "student_course"), count: 0
      assert_select "a[href=?]", new_order_path(plan: "member_permanent"), count: 0
      assert_select "a[href=?]", new_order_path(plan: "member_from_student"), text: /补差价.*130.*升级会员/
      assert_select "a[href=?]", courses_path(anchor: "course-directory"), text: "已包含学员权益 · 去学习"
      assert_select "a[href=?]", profile_install_path, text: "去复制安装提示词"
    end
  end

  test "补差套餐未启用时学员不回退到重复全价购买，会员不显示重复购买" do
    create_plans
    Plan.find_by!(plan_code: "member_from_student").update!(active: false)
    student = users(:one)
    student.update_columns(role: "student")
    sign_in student
    [join_path, plans_path].each do |path|
      get path
      assert_response :success
      assert_select "a[href=?]", new_order_path(plan: "member_permanent"), count: 0
      assert_select "a[href=?]", new_order_path(plan: "student_course"), count: 0
      assert_includes response.body, "补差升级暂不可选"
    end

    sign_out student
    student.update_columns(role: "member", member_expire_at: 1.year.from_now)
    sign_in student
    [join_path, plans_path].each do |path|
      get path
      assert_response :success
      assert_select "a[href=?]", new_order_path(plan: "member_permanent"), count: 0
      assert_select "a[href=?]", new_order_path(plan: "student_course"), count: 0
      assert_select "a[href=?]", users_profile_path, text: "查看我的会员权益"
    end
  end

  private

  def profile_install_path
    users_profile_path(anchor: "ai-install")
  end

  def signup_install_path
    new_user_registration_path(return_to: profile_install_path)
  end

  def create_plans
    Plan.create!(plan_code: "welcome", name: "访客", price_cents: 0, quota: 15, active: true)
    Plan.create!(plan_code: "student_course", name: "学员", price_cents: 26800, quota: 15, active: true, is_student_upgrade: true)
    Plan.create!(plan_code: "member_permanent", name: "会员", price_cents: 39800, quota: nil, active: true, is_member_upgrade: true)
    Plan.create!(plan_code: "member_from_student", name: "学员升级会员", price_cents: 13000, quota: nil, active: true, is_member_upgrade: true)
  end
end
