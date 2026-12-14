// Copyright (c) 2026 the rbfx project.
// This work is licensed under the terms of the MIT license.
// For a copy, see <https://opensource.org/licenses/MIT> or the accompanying LICENSE file.

// Engine-host compilation stage as a BuildStep: the one step that shells out to CMake to produce the
// host binaries the rest of the plan then packages. The shared "--build" driving lives here; the
// toolchain arguments, the compile target, the proof of what the compile produced and the engine
// feature selection the tree has to match are the platform's, reached through
// owner_.ConfigureEngineBuildArgs / GetEngineBuildTarget / VerifyEngineArtifacts /
// CollectFeatureReconfigure. The build-tree probing it leans on (LocateEngineBuildTree,
// ReadCMakeCacheEntry) is on BuildPlatform because the emscripten-backed platforms need it too.

#include "../../Assets/TextureImportSettings.h"
#include "../BuildPlatform.h"
#include "../BuildSettings.h"
#include "../EngineArtifactCache.h"
#include "BuildSteps.h"

#include <Urho3D/Core/StringUtils.h>
#include <Urho3D/Core/Context.h>
#include <Urho3D/IO/FileSystem.h>
#include <Urho3D/IO/File.h>
#include <Urho3D/IO/Log.h>

#include <EASTL/algorithm.h>
#include <EASTL/sort.h>

namespace Urho3D
{

// Include all externally configurable CMake entries except the module switches, then replace
// those switches with the requested values. Sorting makes cache-file ordering irrelevant.
// The base tree, platform and SDK identity isolate unrelated build configurations. Source
// edits deliberately require Incremental/Rebuild, just as they do without artifact caching.
ea::string EngineBuildStep::CacheSignature(const ea::string& tree, bool requested) const
{
    ea::vector<ea::string> entries;
    File cache(owner_.context(), tree + "CMakeCache.txt", FILE_READ);
    while (!cache.IsEof())
    {
        const ea::string line = cache.ReadLine();
        if (line.empty() || line.front() == '#' || line.find("//") == 0)
            continue;
        const auto colon = line.find(':');
        const auto equal = line.find('=');
        if (colon == ea::string::npos || equal == ea::string::npos || colon > equal)
            continue;
        const ea::string key = line.substr(0, colon);
        const ea::string type = line.substr(colon + 1, equal - colon - 1);
        const bool module = ea::any_of(GetEngineModules().begin(), GetEngineModules().end(),
            [&](const EngineModuleInfo& info) { return info.name_ == key; });
        if (!module && key != "URHO3D_WECHAT_GLX" && key != "WECHAT_GLX_ARCHIVE"
            && type != "INTERNAL" && type != "STATIC")
            entries.push_back(line);
    }
    if (requested)
        owner_.CollectEngineModuleDefines(entries);
    else
    {
        const bool glx = owner_.ReadCMakeCacheEntry(tree + "CMakeCache.txt", "URHO3D_WECHAT_GLX").comparei("ON") == 0;
        entries.push_back(glx ? "URHO3D_WECHAT_GLX=ON" : "URHO3D_WECHAT_GLX=OFF");
        for (const EngineModuleInfo& module : GetEngineModules())
            entries.push_back(module.name_ + "=" + owner_.ReadCMakeCacheEntry(tree + "CMakeCache.txt", module.name_));
    }
    for (const char* key : {"CMAKE_HOME_DIRECTORY", "CMAKE_GENERATOR", "CMAKE_GENERATOR_PLATFORM", "CMAKE_GENERATOR_TOOLSET"})
        entries.push_back(ea::string(key) + "=" + owner_.ReadCMakeCacheEntry(tree + "CMakeCache.txt", key));
    ea::sort(entries.begin(), entries.end());
    ea::string signature = "minigame-artifacts-v1\n" + tree + "\n"
        + owner_.platform()->platform_ + "\n" + NormalizeDir(owner_.platform()->engineBin_) + "\n"
        + owner_.platform()->emsdkRoot_ + "\n";
    for (const ea::string& entry : entries)
        signature += entry + "\n";
    const ea::string sdk = owner_.ReadCMakeCacheEntry(tree + "CMakeCache.txt", "EMSCRIPTEN_ROOT_PATH");
    File version(owner_.context(), AddTrailingSlash(sdk) + "emscripten-version.txt", FILE_READ);
    if (version.IsOpen())
        signature += Format("sdk-version={}\n", version.GetChecksum());
    return signature;
}

bool EngineBuildStep::SaveArtifacts(const ea::string& tree, bool requested, ea::string& message)
{
    EngineArtifactCache cache(owner_.context(), tree + "engine-artifact-cache");
    return cache.Store(CacheSignature(tree, requested), NormalizeDir(owner_.platform()->engineBin_), message);
}

bool EngineBuildStep::MarkBuildPending(const ea::string& tree, ea::string& message)
{
    if (!owner_.platform()->IsMinigame())
        return true;
    File pending(owner_.context(), tree + "engine-artifact-build-pending", FILE_WRITE);
    if (pending.IsOpen() && pending.WriteString("Compile must finish before these artifacts can be imported."))
        return true;
    message = Format("Cannot mark engine build pending in '{}'", tree);
    return false;
}

bool EngineBuildStep::Run(ea::string& message)
{
    const BuildPlatformData* platform = owner_.platform();
    const bool compiling = platform->engineBuild_ != EngineBuildMode::Never;

    ea::string tree, cmakeCommand, generator;
    ea::string locateError;
    const bool treeFound = owner_.LocateEngineBuildTree(tree, cmakeCommand, generator, locateError);

    ea::vector<ea::string> featureDefines;
    bool needsReconfigure = false;
    if (treeFound && !owner_.CollectFeatureReconfigure(tree, featureDefines, needsReconfigure, message))
        return false;

    auto* fs = owner_.context()->GetSubsystem<FileSystem>();
    bool incompleteBuild = false;
    if (treeFound && platform->IsMinigame())
    {
        EngineArtifactCache cache(owner_.context(), tree + "engine-artifact-cache");
        if (!compiling)
        {
            const ea::string hit = cache.Find(CacheSignature(tree, true));
            if (!hit.empty())
            {
                owner_.SetEngineArtifactDir(hit);
                URHO3D_LOGINFO("[Build] Engine artifact cache hit: '{}' (no configure or compile)", hit);
                return true;
            }
        }
        incompleteBuild = fs->FileExists(tree + "engine-artifact-build-pending");
        // Import an existing successful legacy build before switching its module selection.
        // A newer CMake cache or a failed editor build cannot certify the old output pair.
        const ea::string bin = NormalizeDir(platform->engineBin_);
        ea::string ignored;
        const bool importable = !incompleteBuild && owner_.VerifyEngineArtifacts(bin, ignored)
            && fs->GetLastModifiedTime(tree + "CMakeCache.txt") <= fs->GetLastModifiedTime(bin + MinigameHostName + ".js")
            && fs->GetLastModifiedTime(tree + "CMakeCache.txt") <= fs->GetLastModifiedTime(bin + MinigameHostName + ".wasm");
        if (importable && !SaveArtifacts(tree, false, message))
            return false;
        // Also recover from missing/partial products, even when CMake already has the requested flags.
        incompleteBuild = !importable;
        URHO3D_LOGINFO("[Build] Engine artifact cache miss; {}",
            compiling ? "explicit engine build requested" : "using or compiling the selected module configuration");
    }

    // A tree that cannot be found is only a problem when this step needed it: to compile into, or
    // to apply a module selection. "Do not compile" over a prebuilt engine - binaries assembled
    // from a tree that never existed on this machine - keeps working without one. A tree needed
    // for a compile is instead configured on the spot by the platform: the whole point of the
    // editor is that a first build needs nothing but the platform fields a user filled in.
    if (!treeFound && compiling)
    {
        // The module selection is spelled out for the fresh tree in the same pass: the configure
        // that creates a tree is the right place for it, because the alternative - fixing the
        // selection up afterwards - would trigger a reconfigure the moment the tree was built.
        owner_.CollectEngineModuleDefines(featureDefines);

        ea::string firstTimeCmake;
        ea::vector<ea::string> firstTimeArguments;
        if (!owner_.ConfigureEngineBuildTreeFromScratch(
                tree, firstTimeCmake, firstTimeArguments, featureDefines, message))
        {
            // A platform that cannot name a reason leaves the locate report as the failure; it is
            // the one that named the missing tree, which is what the user has to act on.
            if (message.empty())
                message = locateError;
            return false;
        }

        URHO3D_LOGINFO("[Build] No build tree found; configuring one from scratch at '{}'", tree);
        return owner_.StartProcess(firstTimeCmake.empty() ? ea::string("cmake") : firstTimeCmake,
            firstTimeArguments,
            [this](ea::string& resumeMessage) { return StartCompile(resumeMessage); }, message);
    }

    // A module selection with no tree to reach and no compile to rebuild one: the locate report is
    // the whole truth of it.
    if (!treeFound && !platform->disabledEngineModules_.empty())
    {
        message = locateError;
        return false;
    }

    if (!treeFound)
    {
        URHO3D_LOGINFO("[Build] Engine compile skipped: no build tree found and no module is disabled");
        return true;
    }

    if (!compiling && !needsReconfigure && !incompleteBuild)
    {
        URHO3D_LOGINFO("[Build] Engine compile skipped: the build tree already matches the module selection");
        return true;
    }

    if (needsReconfigure)
    {
        // -D on top of the existing cache is the whole reconfigure: the toolchain, the generator and
        // every other setting of the original configure already live in that cache. The source
        // directory is the one thing it has to name, because -S cannot be reconstructed from
        // anything else.
        const ea::string sourceDir = owner_.ReadCMakeCacheEntry(
            RemoveTrailingSlash(tree) + "/CMakeCache.txt", "CMAKE_HOME_DIRECTORY");
        if (sourceDir.empty())
        {
            message = Format("Cannot reconfigure '{}': its CMake cache does not name the source "
                "directory it was configured from.", tree);
            return false;
        }

        ea::vector<ea::string> arguments;
        if (!owner_.ConfigureEngineBuildArgs(arguments, cmakeCommand, tree, message))
            return false;
        arguments.push_back("-S");
        arguments.push_back(RemoveTrailingSlash(sourceDir));
        arguments.push_back("-B");
        arguments.push_back(RemoveTrailingSlash(tree));
        for (const ea::string& define : featureDefines)
            arguments.push_back("-D" + define);

        // The compile that follows runs even in "do not compile" mode: the selection changed, and a
        // package assembled from the old module would not match what the checkboxes describe.
        if (!MarkBuildPending(tree, message))
            return false;
        URHO3D_LOGINFO("[Build] Engine module selection changed; reconfiguring the build tree first");
        return owner_.StartProcess(cmakeCommand.empty() ? ea::string("cmake") : cmakeCommand, arguments,
            [this](ea::string& resumeMessage) { return StartCompile(resumeMessage); }, message);
    }

    return StartCompile(message);
}

bool EngineBuildStep::StartCompile(ea::string& message)
{
    const BuildPlatformData* platform = owner_.platform();

    ea::string tree, cmakeCommand, generator;
    if (!owner_.LocateEngineBuildTree(tree, cmakeCommand, generator, message))
        return false;

    ea::vector<ea::string> arguments;
    if (!owner_.ConfigureEngineBuildArgs(arguments, cmakeCommand, tree, message))
        return false;

    arguments.push_back("--build");
    arguments.push_back(RemoveTrailingSlash(tree));
    arguments.push_back("--target");
    arguments.push_back(owner_.GetEngineBuildTarget());

    // Multi-config generators pick the configuration at build time, and the engine binary
    // directory already names it (".../bin/Release"). Single-config trees baked theirs in at
    // configure time and ignore --config, so it is not passed to them at all.
    const bool multiConfig = generator.find("Visual Studio") != ea::string::npos
        || generator.find("Xcode") != ea::string::npos
        || generator.find("Multi-Config") != ea::string::npos;
    if (multiConfig)
    {
        const ea::string config = GetFileNameAndExtension(RemoveTrailingSlash(NormalizeDir(platform->engineBin_)));
        const char* const knownConfigs[] = {"Debug", "Release", "RelWithDebInfo", "MinSizeRel"};
        const char* const* const configEnd = knownConfigs + 4;
        const bool configKnown = ea::find_if(knownConfigs, configEnd,
            [&config](const char* known) { return config.comparei(known) == 0; }) != configEnd;
        arguments.push_back("--config");
        arguments.push_back(configKnown ? config : ea::string("Release"));
    }

    if (platform->engineBuild_ == EngineBuildMode::Rebuild)
        arguments.push_back("--clean-first");

    if (!MarkBuildPending(tree, message))
        return false;

    // The cache names the exact cmake that configured the tree; only a tree configured by a cmake
    // since gone from the machine falls back to whatever the editor finds on PATH.
    return owner_.StartProcess(cmakeCommand.empty() ? ea::string("cmake") : cmakeCommand, arguments,
        [this](ea::string& resumeMessage) { return Finalize(resumeMessage); }, message);
}

bool EngineBuildStep::Finalize(ea::string& message)
{
    const ea::string bin = NormalizeDir(owner_.platform()->engineBin_);
    if (!owner_.VerifyEngineArtifacts(bin, message))
        return false;

    if (owner_.platform()->IsMinigame())
    {
        ea::string tree, cmake, generator;
        if (!owner_.LocateEngineBuildTree(tree, cmake, generator, message)
            || !SaveArtifacts(tree, false, message))
            return false;
        auto* fs = owner_.context()->GetSubsystem<FileSystem>();
        if (fs->FileExists(tree + "engine-artifact-build-pending")
            && !fs->Delete(tree + "engine-artifact-build-pending"))
        {
            message = "Could not clear the engine build pending marker.";
            return false;
        }
        URHO3D_LOGINFO("[Build] Saved engine artifact cache for the selected modules");
    }
    URHO3D_LOGINFO("[Build] Engine host is up to date in '{}'", bin);
    return true;
}

} // namespace Urho3D
