require "test_helper"

# 缓存安全回归测试：鉴权/个性化页面必须输出 private, no-store 禁止 CDN 公共缓存，
# 防止会员内容或 302 重定向响应被缓存后错误回放（2026-09-05 事故）。
class CacheControlHeadersTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  test "会员课程小节输出 private no-store" do
    chapter = Chapter.create!(course: Course.create!(title: "缓存测试课", access_level: 1, is_published: true), title: "缓存测试章", access_level: 1, is_published: true)
    lesson = Lesson.create!(chapter: chapter, title: "缓存测试小节", access_level: 1, is_published: true, sort_num: 1)
    get lesson_path(lesson)
    assert_equal "private, no-store", response.headers["Cache-Control"]
  ensure
    lesson&.destroy!
    chapter&.destroy!
    chapter&.course&.destroy!
  end

  test "金字塔页面输出 private no-store" do
    get pyramid_path(market: "CN")
    assert_response :success
    assert_equal "private, no-store", response.headers["Cache-Control"]
  end

  test "共享登录态布局的公开页面也禁止公共缓存" do
    [root_path, terms_path, ai_assistant_path, articles_path, window_watch_path].each do |path|
      get path
      assert_response :success
      assert_equal "private, no-store", response.headers["Cache-Control"], path
    end
  end

  test "匿名消息页的登录重定向禁止公共缓存" do
    get messages_path
    assert_redirected_to new_user_session_path
    assert_equal "private, no-store", response.headers["Cache-Control"]
  end

  test "三档文章权限及缓存安全" do
    public_article = Article.create!(title: "缓存公开文章", content: "public", access_level: 0, is_published: true)
    student_article = Article.create!(title: "缓存学员文章", content: "student", access_level: 1, is_published: true)
    member_article = Article.create!(title: "缓存会员文章", content: "member", access_level: 2, is_published: true)
    student = User.create!(email: "cache-student@test.local", password: "Example2027!", nickname: "缓存学员", role: "student", confirmed_at: Time.current, onboarded_at: Time.current)
    member = User.create!(email: "cache-member@test.local", password: "Example2027!", nickname: "缓存会员", role: "member", member_expire_at: 1.year.from_now, confirmed_at: Time.current, onboarded_at: Time.current)
    [[nil, [public_article]], [student, [public_article, student_article]], [member, [public_article, student_article, member_article]], [users(:two), [public_article, student_article, member_article]]].each do |user, visible|
      sign_in user if user
      get articles_path
      assert_response :success
      assert_equal "private, no-store", response.headers["Cache-Control"]
      [public_article, student_article, member_article].each do |article|
        if visible.include?(article)
          assert_includes response.body, article.title
        else
          refute_includes response.body, article.title
        end
        get article_path(article)
        assert_equal "private, no-store", response.headers["Cache-Control"]
        visible.include?(article) ? assert_response(:success) : assert_response(:redirect)
        get articles_path
      end
      sign_out user if user
    end
  end
end
