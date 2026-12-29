#include "flutter/shell/common/shorebird/shorebird.h"

#include "gtest/gtest.h"

namespace flutter {
namespace testing {
TEST(Shorebird, GetValueFromYamlValueExists) {
  std::string yaml = "appid: com.example.app\nversion: 1.0.0\n";
  std::string key = "appid";
  std::string value = GetValueFromYaml(yaml, key);
  EXPECT_EQ(value, "com.example.app");
}

TEST(Shorebird, GetValueFromYamlValueDoesNotExist) {
  std::string yaml = "appid: com.example.app\nversion: 1.0.0\n";
  std::string key = "appid2";
  std::string value = GetValueFromYaml(yaml, key);
  EXPECT_EQ(value, "");
}

TEST(Shorebird, ParseVersionJsonReadsVersionAndBuildNumber) {
  auto version = ParseVersionJson(
      R"({"app_name":"a","version":"1.0.0","build_number":"2"})");
  ASSERT_TRUE(version.has_value());
  EXPECT_EQ(version->version, "1.0.0");
  EXPECT_EQ(version->build_number, "2");
}

// What flutter_tools writes for `version: 1.0.0`.
TEST(Shorebird, ParseVersionJsonWithoutBuildNumber) {
  auto version = ParseVersionJson(R"({"app_name":"a","version":"1.0.0"})");
  ASSERT_TRUE(version.has_value());
  EXPECT_EQ(version->version, "1.0.0");
  EXPECT_EQ(version->build_number, "");
}

TEST(Shorebird, ParseVersionJsonWithoutVersion) {
  EXPECT_FALSE(ParseVersionJson(R"({"app_name":"a"})").has_value());
  EXPECT_FALSE(ParseVersionJson(R"({"version":null})").has_value());
  EXPECT_FALSE(ParseVersionJson("[]").has_value());
  EXPECT_FALSE(ParseVersionJson("not json").has_value());
  EXPECT_FALSE(ParseVersionJson("").has_value());
}
}  // namespace testing
}  // namespace flutter