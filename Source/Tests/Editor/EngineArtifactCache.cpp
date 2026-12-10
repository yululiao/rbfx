// Copyright (c) 2026 the rbfx project.
// This work is licensed under the terms of the MIT license.
#include <Editor/Build/EngineArtifactCache.h>
#include <Editor/Build/BuildPlatform.h>
#include <Editor/Build/BuildSettings.h>
#include <Editor/Build/Stages/BuildSteps.h>
#include <Urho3D/Core/Context.h>
#include <Urho3D/IO/File.h>
#include <Urho3D/IO/FileSystem.h>
#include <catch2/catch_amalgamated.hpp>
#include <chrono>

using namespace Urho3D;

namespace
{
struct Fixture
{
    SharedPtr<Context> context_{MakeShared<Context>()};
    FileSystem* fs_{};
    ea::string root_;
    Fixture()
    {
        context_->RegisterSubsystem(MakeShared<FileSystem>(context_));
        fs_ = context_->GetSubsystem<FileSystem>();
        root_ = fs_->GetTemporaryDir() + "rbfx-engine-cache-test-"
            + ea::to_string(std::chrono::steady_clock::now().time_since_epoch().count()) + "/";
        REQUIRE(fs_->CreateDirsRecursive(root_ + "bin/Release/"));
    }
    ~Fixture() { fs_->RemoveDir(root_, true); }
    void Write(const ea::string& path, const ea::string& text)
    {
        File file(context_, path, FILE_WRITE);
        REQUIRE(file.IsOpen());
        REQUIRE(file.WriteString(text));
    }
    ea::string Read(const ea::string& path)
    {
        File file(context_, path, FILE_READ);
        REQUIRE(file.IsOpen());
        return file.ReadString();
    }
    void Artifacts(const ea::string& value)
    {
        Write(root_ + "bin/Release/MinigamePlayer.js", "js-" + value);
        Write(root_ + "bin/Release/MinigamePlayer.wasm", "wasm-" + value);
    }
    void Configure(bool timeline)
    {
        ea::string text = "CMAKE_COMMAND:INTERNAL=unused-test-cmake\nCMAKE_GENERATOR:INTERNAL=Ninja\n";
        text += "CMAKE_HOME_DIRECTORY:INTERNAL=" + root_ + "\n";
        text += "CMAKE_BUILD_TYPE:STRING=Release\nURHO3D_MINIGAME:BOOL=ON\n";
        for (const EngineModuleInfo& module : GetEngineModules())
            text += module.name_ + ":BOOL=" + ((!timeline && module.name_ == "URHO3D_TIMELINE") ? "OFF\n" : "ON\n");
        File cache(context_, root_ + "CMakeCache.txt", FILE_WRITE);
        REQUIRE(cache.Write(text.c_str(), text.size()) == text.size());
    }
};

class TestPlatform : public MinigameBuildPlatform
{
public:
    TestPlatform(Context* context, BuildPlatformData& data) : MinigameBuildPlatform(context) { platform_ = &data; }
    bool ConfigureEngineBuildArgs(ea::vector<ea::string>&, const ea::string&, const ea::string&,
        ea::string& message) const override
    {
        message = "compile requested";
        return false; // Never launch an external compiler in these tests.
    }
};
}

TEST_CASE("Engine snapshots retain multiple configurations and verify both artifacts", "[engine-cache]")
{
    Fixture f;
    EngineArtifactCache cache(f.context_, f.root_ + "cache");
    ea::string message;
    REQUIRE(cache.Find("timeline=ON").empty());
    f.Artifacts("A");
    REQUIRE(cache.Store("timeline=ON", f.root_ + "bin/Release", message));
    f.Artifacts("B");
    REQUIRE(cache.Store("timeline=OFF", f.root_ + "bin/Release", message));
    const auto a = cache.Find("timeline=ON");
    const auto b = cache.Find("timeline=OFF");
    REQUIRE_FALSE(a.empty());
    REQUIRE_FALSE(b.empty());
    REQUIRE(a != b);
    CHECK(f.Read(a + "MinigamePlayer.wasm") == "wasm-A");
    CHECK(f.Read(b + "MinigamePlayer.wasm") == "wasm-B");
    CHECK(cache.Find("other-toolchain").empty());
    f.Write(a + "MinigamePlayer.js", "js-Z"); // same size, different checksum
    CHECK(cache.Find("timeline=ON").empty());
    CHECK_FALSE(cache.Find("timeline=OFF").empty());
    REQUIRE(f.fs_->Delete(b + "MinigamePlayer.wasm"));
    CHECK(cache.Find("timeline=OFF").empty());
}

TEST_CASE("Engine snapshot replacement failure never publishes a mixed pair", "[engine-cache]")
{
    Fixture f;
    EngineArtifactCache cache(f.context_, f.root_ + "cache");
    ea::string message;
    f.Artifacts("old");
    REQUIRE(cache.Store("config", f.root_ + "bin/Release", message));
    f.Write(f.root_ + "bin/Release/MinigamePlayer.js", "new-js");
    REQUIRE(f.fs_->Delete(f.root_ + "bin/Release/MinigamePlayer.wasm"));
    CHECK_FALSE(cache.Store("config", f.root_ + "bin/Release", message));
    CHECK(cache.Find("config").empty());
    f.Artifacts("recovered");
    REQUIRE(cache.Store("config", f.root_ + "bin/Release", message));
    const auto entry = cache.Find("config");
    REQUIRE_FALSE(entry.empty());
    f.Write(entry + "complete", "different-signature");
    CHECK(cache.Find("config").empty());
}

TEST_CASE("Engine build switches A B A B without configuring or replacing the active tree", "[engine-cache]")
{
    Fixture f;
    BuildPlatformData data;
    data.platform_ = "Douyin";
    data.engineBin_ = f.root_ + "bin/Release";
    ea::string message;
    // Seed A and B exactly as existing completed builds are imported by the editor.
    for (bool timeline : {true, false})
    {
        data.disabledEngineModules_.clear();
        if (!timeline)
            data.disabledEngineModules_.push_back("URHO3D_TIMELINE");
        f.Configure(timeline);
        f.Artifacts(timeline ? "A" : "B");
        TestPlatform platform(f.context_, data);
        EngineBuildStep step(platform);
        REQUIRE(step.Run(message));
    }
    for (bool timeline : {true, false, true, false})
    {
        data.disabledEngineModules_.clear();
        if (!timeline)
            data.disabledEngineModules_.push_back("URHO3D_TIMELINE");
        TestPlatform platform(f.context_, data);
        EngineBuildStep step(platform);
        REQUIRE(step.Run(message));
        REQUIRE(platform.GetEngineArtifactDir() != NormalizeDir(data.engineBin_));
        CHECK(f.Read(platform.GetEngineArtifactDir() + "MinigamePlayer.wasm") == (timeline ? "wasm-A" : "wasm-B"));
        CHECK(f.Read(f.root_ + "bin/Release/MinigamePlayer.wasm") == "wasm-B");
    }
    SECTION("Changing non-module build settings cannot reuse an old snapshot")
    {
        const ea::string changed = f.Read(f.root_ + "CMakeCache.txt") + "CMAKE_CXX_FLAGS:STRING=-DNEW_BUILD_SETTING\n";
        File cache(f.context_, f.root_ + "CMakeCache.txt", FILE_WRITE);
        REQUIRE(cache.Write(changed.c_str(), changed.size()) == changed.size());
        cache.Close();
        // Both snapshots must miss: choose A while the tree still describes B.
        data.disabledEngineModules_.clear();
        TestPlatform platform(f.context_, data);
        EngineBuildStep step(platform);
        CHECK_FALSE(step.Run(message));
        CHECK(message == "compile requested");
    }
    for (auto mode : {EngineBuildMode::Incremental, EngineBuildMode::Rebuild})
    {
        data.engineBuild_ = mode;
        TestPlatform platform(f.context_, data);
        EngineBuildStep step(platform);
        CHECK_FALSE(step.Run(message));
        CHECK(message == "compile requested");
        CHECK(platform.GetEngineArtifactDir() == NormalizeDir(data.engineBin_));
    }
}

TEST_CASE("An interrupted engine build cannot be imported as a completed snapshot", "[engine-cache]")
{
    Fixture f;
    BuildPlatformData data;
    data.platform_ = "Douyin";
    data.engineBin_ = f.root_ + "bin/Release";
    f.Configure(true);
    f.Artifacts("partial");
    f.Write(f.root_ + "engine-artifact-build-pending", "pending");
    TestPlatform platform(f.context_, data);
    EngineBuildStep step(platform);
    ea::string message;
    CHECK_FALSE(step.Run(message));
    CHECK(message == "compile requested");
    CHECK_FALSE(f.fs_->DirExists(f.root_ + "engine-artifact-cache"));
}

int main(int argc, char** argv) { return Catch::Session().run(argc, argv); }
