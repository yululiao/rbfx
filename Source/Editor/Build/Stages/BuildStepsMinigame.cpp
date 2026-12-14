// Copyright (c) 2026 the rbfx project.
// This work is licensed under the terms of the MIT license.
// For a copy, see <https://opensource.org/licenses/MIT> or the accompanying LICENSE file.

// The shared terminal packaging step of the WeChat and Douyin platforms: the package assembled around the
// minigame build tree. The engine module and the game data each ship as a subpackage - the vendor
// caps the subpackages, so the module goes brotli-compressed for the loader that decompresses it -
// and every manifest (the vendor's game.json and project.config.json, and the engine file layer's
// rbfx_files.json) is generated to describe exactly the subpackages this build produced, so a
// single-variant build and a two-variant build both yield a working package.

#include "../BuildPlatform.h"
#include "../BuildSettings.h"
#include "BuildSteps.h"

#include <Urho3D/Core/Context.h>
#include <Urho3D/Core/StringUtils.h>
#include <Urho3D/IO/File.h>
#include <Urho3D/IO/FileSystem.h>
#include <Urho3D/IO/Log.h>
#include <Urho3D/Resource/ResourceCache.h>
#include <Urho3D/Resource/JSONFile.h>

#include <EASTL/algorithm.h>
#include <EASTL/sort.h>
#include <EASTL/unordered_map.h>

namespace Urho3D
{

namespace
{

/// Vendor budgets for a minigame package: hard upload limits, not guidelines. A package over either
/// number is rejected by the upload tool, which is easier to face in a build log than in an upload
/// dialog.
constexpr unsigned long long MainPackageBudget = 4ull * 1024 * 1024;
constexpr unsigned long long TotalPackageBudget = 20ull * 1024 * 1024;

/// Brotli quality for the compressed engine module. Measured on the 34 MB module: quality 9 lands at
/// a sixth of the size in about a second and a half, quality 11 buys two points more for thirty
/// times the time - the bytes it saves do not pay for the wait, so the step stays at 9.
constexpr int WasmBrotliQuality = 9;

/// Write a generated text file, reporting the path on any failure.
bool WriteTextFile(Context* context, const ea::string& path, const ea::string& text, ea::string& message)
{
    File file(context, path, FILE_WRITE);
    if (!file.IsOpen())
    {
        message = Format("Could not write '{}'.", path);
        return false;
    }
    if (file.Write(text.data(), text.size()) != text.size())
    {
        message = Format("Could not write '{}'.", path);
        return false;
    }
    return true;
}

/// Read a whole text file; false when it cannot be opened.
bool ReadTextFile(Context* context, const ea::string& path, ea::string& text)
{
    File file(context, path, FILE_READ);
    if (!file.IsOpen())
        return false;
    const unsigned size = file.GetSize();
    text.resize(size);
    return size == 0 || file.Read(&text[0], size) == size;
}

/// The main-package bootstrap scripts, in the order MinigamePlayer/CMakeLists.txt stages them.
constexpr const char* BootstrapScripts[] = {
    "game.js", "rbfx_env.js", "rbfx_game_config.js", "weapp-adapter.js", "minigame_runtime.js",
    "minigame_files.js", "minigame_sdk.js", "loading_config.js", "loading.js"};

/// The wasm subpackage entry script, staged as that subpackage's game.js.
constexpr const char* SubpackageEntryScript = "subpackage_game.js";

/// Directory the build tree staged its bootstrap from, as recorded by the engine build (see
/// MinigamePlayer/CMakeLists.txt). Empty for a tree staged before that marker existed.
ea::string ReadBootstrapSourceDir(Context* context, const ea::string& bin)
{
    ea::string text;
    if (!ReadTextFile(context, bin + "rbfx_minigame_source.txt", text))
        return {};
    while (!text.empty() && (text.back() == '\n' || text.back() == '\r' || text.back() == ' '))
        text.pop_back();
    return text.empty() ? ea::string{} : NormalizeDir(text);
}

/// Overwrite one staged script with its source when the two differ. The bootstrap scripts are
/// plain files the engine build copies while staging, so editing one dirties no target: a package
/// assembled against a pre-built engine would ship the copies from the last engine build, for as
/// long as nobody happens to rebuild it. Refreshing here keeps what ships in step with the sources.
bool RefreshStagedScript(Context* context, const ea::string& sourceDir, const ea::string& sourceName,
    const ea::string& targetPath, unsigned& refreshed, ea::string& message)
{
    const ea::string source = sourceDir + sourceName;
    ea::string sourceText;
    if (!ReadTextFile(context, source, sourceText))
        return true; // the sources are not reachable from here: keep what the build staged
    ea::string targetText;
    if (ReadTextFile(context, targetPath, targetText) && targetText == sourceText)
        return true;
    auto* fs = context->GetSubsystem<FileSystem>();
    if (!fs->Copy(source, targetPath))
    {
        message = Format("Could not refresh '{}' from '{}'.", targetPath, source);
        return false;
    }
    ++refreshed;
    return true;
}

/// Subpackage directory names the build tree may carry, in the order the config prefers them: the
/// standard variant first, the legacy-compatible one as the fallback for devices that need it.
ea::vector<ea::string> FindWasmSubpackages(FileSystem* fs, const ea::string& bin)
{
    ea::vector<ea::string> names;
    for (const ea::string& name : {MinigameWasmSubpackageName, MinigameWasmSubpackageName + "_compatible"})
    {
        if (fs->DirExists(bin + name))
            names.push_back(name);
    }
    return names;
}

/// Extensions the vendor tool collects into its simulator file system. Measured in the tool's
/// own code, not in any document: its pipeline globs exactly this list (getWhiteList() feeding
/// ALLOWED_MICROGAME_EXTS_REG in the installed tool's dist/pages/main-helper/index.js), and a
/// file whose extension is missing here is never staged - present on disk yet unreadable at
/// run time, which surfaces as readFileSync failures for files that are right there. The list
/// spans the media types and the engine ecosystems the tool supports (Cocos .ani/.scene/.atlas,
/// LayaAir .lmat/.ls/.lh, Egret .dbbin, ...); engine-private extensions (.lua, .mdl,
/// .renderpath, ...) are not in it. Version-sensitive: re-read it from the tool whenever the
/// filter seems to change. Extensions match the file-name tail, so a file carrying the rename
/// suffix below stays collectable.
constexpr const char* const VendorSafeExtensions[] = {
    ".json", ".js", ".png", ".jpg", ".jpeg", ".gif", ".svg", ".cer", ".mp3", ".aac", ".m4a",
    ".mp4", ".wav", ".flac", ".ape", ".ogg", ".wma", ".midi", ".ogv", ".webm", ".mkv", ".ttc",
    ".ttf", ".woff", ".otf", ".obj", ".dae", ".fbx", ".mtl", ".stl", ".3ds", ".pvr", ".plist",
    ".fnt", ".gz", ".ccz", ".bmp", ".atlas", ".swf", ".ani", ".part", ".proto", ".bin", ".sk",
    ".mipmaps", ".txt", ".zip", ".tt", ".map", ".silk", ".dbbin", ".dbmv", ".etc", ".lmat",
    ".lm", ".ls", ".lh", ".lani", ".lav", ".lsani", ".ltc", ".xml", ".pkm", ".scene", ".csv",
    ".prefab", ".mesh", ".wasm", ".br", ".heic", ".astc", ".ico", ".cur", ".dat", ".dds", ".glb",
    ".gltf", ".ktx", ".lmani", ".lml", ".skel"};
/// Appended to every file whose extension is outside the list above: itself a listed extension,
/// so the renamed file keeps passing the vendor filter, and the file manifest maps it back onto
/// the engine-visible name.
constexpr const char* VendorRenameSuffix[] = {".dat"};

bool HasDouyinSafeExtension(const ea::string& fileName)
{
    const ea::string extension = GetExtension(fileName);
    for (const char* const extensionSafe : VendorSafeExtensions)
    {
        if (extension == extensionSafe)
            return true;
    }
    return false;
}

} // namespace

bool MinigameRuntimeStep::Run(ea::string& message)
{
    auto* fs = owner_.context()->GetSubsystem<FileSystem>();
    const BuildPlatformData* platform = owner_.platform();
    const ea::string bin = NormalizeDir(platform->engineBin_);

    // The build staged the bootstrap beside the module; without it there is no entry document and
    // the rest of the assembly would produce a package that cannot start.
    if (!fs->DirExists(bin + "minigame"))
    {
        message = Format("'{}' has no 'minigame' directory. Build the MinigamePlayer target in the "
            "minigame build tree first: cmake --build <tree> --target MinigamePlayer.", bin);
        return false;
    }

    // Whatever the tree produced: the standard variant, the legacy-compatible one, or both side by
    // side (one per build tree). A single variant is a valid package - the regenerated config points
    // both of its engine entries at it.
    const ea::vector<ea::string> wasmSubpackages = FindWasmSubpackages(fs, bin);
    if (wasmSubpackages.empty())
    {
        message = Format("'{}' has no wasm subpackage. Build the MinigamePlayer target in the "
            "minigame build tree first: cmake --build <tree> --target MinigamePlayer.", bin);
        return false;
    }

    ea::vector<ea::string> dataFiles;
    fs->ScanDir(dataFiles, owner_.resourceDir(), "*", SCAN_FILES | SCAN_RECURSIVE);
    hasGameData_ = !dataFiles.empty();

    if (!StageBootstrap(bin, message))
        return false;
    for (const ea::string& name : wasmSubpackages)
    {
        if (!StageWasmSubpackage(bin, name, message))
            return false;
    }
    if (!WriteGameConfig(wasmSubpackages, message))
        return false;
    // Before the renames and the manifest scan: the host plays the game audio itself (there is
    // no WebAudio for the engine to mix into), and the vendor audio player documents no ogg,
    // so the staged ogg files become m4a here and the scan below lists the results.
    if (!TranscodeStagedAudio(message))
        return false;
    // Before the manifest scan: the renames are what the scan has to see, and the manifest is
    // what maps the engine-visible names back onto the renamed files.
    ea::unordered_map<ea::string, ea::string> vendorRenames;
    if (!RenameForVendorCompatibility(vendorRenames, message))
        return false;
    if (!WriteFileManifest(vendorRenames, message))
        return false;
    // After the manifest scan: the placeholder is not a game file and must not be listed.
    if (!EnsureDataSubpackageEntry(message))
        return false;
    if (!WriteGameManifest(wasmSubpackages, message))
        return false;
    if (!WriteProjectConfig(message))
        return false;
    if (platform->IsWeChat() && !PrepareWeChatJavaScript(message))
        return false;

    ReportPackageSizes();
    URHO3D_LOGINFO("[Build] {} package is ready in '{}'; open the directory with the vendor developer tool",
        platform->platform_, owner_.outputDir());
    return true;
}

bool MinigameRuntimeStep::PrepareWeChatJavaScript(ea::string& message)
{
    auto* fs = owner_.context()->GetSubsystem<FileSystem>();
    auto* cache = owner_.context()->GetSubsystem<ResourceCache>();
    const auto script = cache->GetFile("Build/prepare_wechat_js.cjs");
    if (!script || !fs->FileExists(script->GetAbsoluteName()))
    {
        message = "Missing EditorData/Build/prepare_wechat_js.cjs; update the editor data alongside the editor.";
        return false;
    }
    auto& platform = static_cast<EmscriptenBuildPlatform&>(owner_);
    const ea::string toolchain = platform.ResolveEmscriptenRoot(message);
    if (toolchain.empty())
        return false;
    ea::string output;
    const int exitCode = fs->SystemRun(owner_.ResolveEmsdkNode(),
        {script->GetAbsoluteName(), RemoveTrailingSlash(owner_.outputDir()), toolchain}, output);
    if (exitCode != 0)
    {
        message = Format("WeChat JavaScript compatibility conversion failed: {}", output);
        return false;
    }
    URHO3D_LOGINFO("[Build] {}", output.trimmed());
    return true;
}

bool MinigameRuntimeStep::StageBootstrap(const ea::string& bin, ea::string& message)
{
    auto* fs = owner_.context()->GetSubsystem<FileSystem>();
    const ea::string& outputDir = owner_.outputDir();

    // The tree stages the bootstrap (game.js and the layers it requires) in one directory; the
    // vendor runtime runs the package root's game.js first and the requires between them are
    // relative, so the whole set moves together. rbfx_game_config.js comes along as the template and
    // is regenerated right after.
    if (!fs->CopyDir(bin + "minigame", outputDir))
    {
        message = Format("Could not copy the bootstrap scripts from '{}'.", bin + "minigame");
        return false;
    }

    // Copied, but not necessarily current: the staging runs when the engine target is built, and
    // the editor assembles packages against whatever build tree 'EngineBin' points at.
    const ea::string sourceDir = ReadBootstrapSourceDir(owner_.context(), bin);
    if (!sourceDir.empty())
    {
        unsigned refreshed = 0;
        for (const char* const script : BootstrapScripts)
        {
            const ea::string targetPath = outputDir + script;
            if (!RefreshStagedScript(owner_.context(), sourceDir, ea::string("js/") + script,
                targetPath, refreshed, message))
                return false;
        }
        if (refreshed > 0)
        {
            URHO3D_LOGINFO("[Build] refreshed {} bootstrap script(s) from '{}js': the staged copies "
                "were older than the sources", refreshed, sourceDir);
        }
    }

    if (!fs->FileExists(outputDir + "game.js"))
    {
        message = Format("'{}' contains no game.js; the package would have no entry point.",
            bin + "minigame");
        return false;
    }
    return true;
}

bool MinigameRuntimeStep::StageWasmSubpackage(const ea::string& bin, const ea::string& name,
    ea::string& message)
{
    auto* fs = owner_.context()->GetSubsystem<FileSystem>();
    const ea::string destination = owner_.outputDir() + name + "/";

    // What the build staged into the subpackage directory is the entry script; it requires the
    // module beside itself, and the build keeps the two at the binary directory root, so the entry
    // is copied in here (the same mapping `cmake --install` performs) and the module follows
    // compressed.
    if (!fs->CopyDir(bin + name, destination))
    {
        message = Format("Could not copy the wasm subpackage from '{}'.", bin + name);
        return false;
    }

    // The entry script is staged the same way the bootstrap is, and drifts the same way.
    const ea::string sourceDir = ReadBootstrapSourceDir(owner_.context(), bin);
    if (!sourceDir.empty())
    {
        unsigned refreshed = 0;
        if (!RefreshStagedScript(owner_.context(), sourceDir, ea::string("js/") + SubpackageEntryScript,
            destination + "game.js", refreshed, message))
            return false;
        if (refreshed > 0)
            URHO3D_LOGINFO("[Build] refreshed the '{}' entry script from the sources", name);
    }

    if (!fs->FileExists(destination + "game.js"))
    {
        message = Format("'{}' has no game.js entry script.", bin + name + "/");
        return false;
    }

    const ea::string source = owner_.GetEngineArtifactDir() + MinigameHostName + ".js";
    const ea::string artifact = destination + MinigameHostName + ".js";
    if (!fs->FileExists(source))
    {
        message = Format("'{}' is not there to be copied.", source);
        return false;
    }
    if (!fs->Copy(source, artifact))
    {
        message = Format("Could not copy '{}' to '{}'.", source, artifact);
        return false;
    }

    return CompressWasmModule(bin, destination, message);
}

bool MinigameRuntimeStep::CompressWasmModule(const ea::string& bin, const ea::string& destination,
    ea::string& message)
{
    auto* fs = owner_.context()->GetSubsystem<FileSystem>();
    const ea::string source = owner_.GetEngineArtifactDir() + MinigameHostName + ".wasm";
    if (!fs->FileExists(source))
    {
        message = Format("'{}' is not there to be compressed.", source);
        return false;
    }

    // The vendor loader decompresses a brotli module itself - a package file named *.wasm.br loads
    // from base library 3.7.0.0 on - so the package carries only the compressed form. Shipping the
    // uncompressed module beside it would pay the subpackage budget twice for the same bytes, and
    // inflating in JavaScript was rejected: the platform already decompresses the module, so a
    // script-side inflater would add code and a wait to every start for nothing. The compression
    // itself rides the node inside the emsdk that built the module - its zlib is a brotli encoder -
    // so the pipeline adds no compression dependency of its own; the script is a throwaway written
    // beside the package and removed once it has run.
    ea::string script;
    script += "// Compress the engine module the way the vendor loader reads it. The build step writes\n";
    script += "// this file, runs it once and removes it again; argv: source, target, quality.\n";
    script += "\"use strict\";\n";
    script += "const fs = require(\"fs\");\n";
    script += "const zlib = require(\"zlib\");\n";
    script += "const input = fs.readFileSync(process.argv[2]);\n";
    script += "const output = zlib.brotliCompressSync(input, {params: {\n";
    script += "    [zlib.constants.BROTLI_PARAM_QUALITY]: Number(process.argv[4]),\n";
    script += "    [zlib.constants.BROTLI_PARAM_SIZE_HINT]: input.length}});\n";
    script += "fs.writeFileSync(process.argv[3], output);\n";

    const ea::string scriptPath = owner_.outputDir() + "rbfx_compress_wasm.js";
    if (!WriteTextFile(owner_.context(), scriptPath, script, message))
        return false;

    const ea::string artifact = destination + MinigameHostName + ".wasm.br";
    ea::vector<ea::string> arguments{scriptPath, source, artifact, Format("{}", WasmBrotliQuality)};
    ea::string output;
    const int exitCode = fs->SystemRun(owner_.ResolveEmsdkNode(), arguments, output);
    fs->Delete(scriptPath);

    if (exitCode != 0)
    {
        message = Format("Compressing '{}' failed (exit code {}): {}", source, exitCode, output);
        return false;
    }
    if (!fs->FileExists(artifact))
    {
        message = Format("Compressing '{}' produced no '{}'.", source, artifact);
        return false;
    }

    File wasmHandle(owner_.context(), source, FILE_READ);
    File moduleHandle(owner_.context(), artifact, FILE_READ);
    URHO3D_LOGINFO("[Build] Compressed the engine module for the vendor loader: {} KB -> {} KB; "
        "use a vendor base library supporting Brotli-compressed WebAssembly",
        (wasmHandle.GetSize() + 1023) / 1024, (moduleHandle.GetSize() + 1023) / 1024);
    return true;
}

bool MinigameRuntimeStep::WriteGameConfig(const ea::vector<ea::string>& wasmSubpackages,
    ea::string& message)
{
    // The template the build staged names both variants, which is only true for a package assembled
    // from two trees; regenerate it around what this build actually produced. The first segment of a
    // module path is the subpackage the loading manager downloads, so the config and the payload
    // cannot drift apart. The path ends in .wasm.br: the staging compressed the module and the
    // vendor loader decompresses it in place (base library 3.7.0.0 and newer).
    const auto wasmPath = [](const ea::string& name) { return name + "/" + MinigameHostName + ".wasm.br"; };
    const auto hasSubpackage = [&wasmSubpackages](const ea::string& name)
    {
        return ea::find(wasmSubpackages.begin(), wasmSubpackages.end(), name) != wasmSubpackages.end();
    };
    const ea::string compatibleName = MinigameWasmSubpackageName + "_compatible";

    ea::string standard = hasSubpackage(MinigameWasmSubpackageName)
        ? wasmPath(MinigameWasmSubpackageName) : EMPTY_STRING;
    ea::string compatible = hasSubpackage(compatibleName) ? wasmPath(compatibleName) : EMPTY_STRING;
    // A package carrying only the legacy variant ships it to everyone: it becomes wasm_file (the
    // module every device loads) and the fallback entry stays empty, exactly like a single-standard
    // package.
    if (standard.empty())
    {
        standard = compatible;
        compatible = EMPTY_STRING;
    }

    // Where the loading manager finds the game data; "" would mean the main package, which the
    // vendor budget makes impossible for anything but the smallest project.
    const ea::string dataSubpackage = hasGameData_ ? MinigameDataSubpackageName : EMPTY_STRING;

    ea::string text;
    text += "// Generated by the editor build for this package: it names the subpackages this particular\n";
    text += "// build produced. Keep it dependency-free - rbfx_env.js reads rbfx.game_config lazily, and\n";
    text += "// nothing here may touch the DOM or vendor APIs.\n\n";
    text += "rbfx.game_config = {\n";
    if (owner_.platform()->IsWeChat())
        text += owner_.platform()->wechat_.emscriptenGLX_
            ? "    enable_emscripten_glx: true,\n" : "    enable_emscripten_glx: false,\n";
    text += "    // Engine module location, relative to the package root. A package assembled with a\n";
    text += "    // single variant carries that variant's path in wasm_file and \"\" here.\n";
    text += "    wasm_file: \"" + standard + "\",\n";
    text += "    wasm_file_compatible: \"" + compatible + "\",\n\n";
    text += "    // Data subpackage root name, \"\" when the game data ships in the main package. The\n";
    text += "    // loading manager downloads it before the engine starts; the file manifest maps the\n";
    text += "    // engine-visible names back onto it.\n";
    text += "    data_subpackage: \"" + dataSubpackage + "\",\n\n";
    text += "    // Engine VFS mount point for the game files.\n";
    text += "    data_root: \"Data\",\n\n";
    text += "    // Canvas sizing: true sizes the canvas to the physical resolution (logical size times\n";
    text += "    // the pixel ratio); false keeps the logical resolution and lets the vendor scale it.\n";
    text += "    screen: {native_resolution: true},\n\n";
    text += "    // WeChat debug overlay (off by default); ignored on Douyin.\n";
    text += "    enable_debug: false,\n\n";
    text += "    // Ask the vendor update manager to check for a new package version on every launch.\n";
    text += "    enable_check_update: true\n";
    text += "};\n";

    return WriteTextFile(owner_.context(), owner_.outputDir() + "rbfx_game_config.js", text, message);
}

bool MinigameRuntimeStep::TranscodeStagedAudio(ea::string& message)
{
    auto* fs = owner_.context()->GetSubsystem<FileSystem>();
    const ea::string& resourceDir = owner_.resourceDir();

    // The game data staged so far carries the master audio (ogg is the engine-side format;
    // desktop and web decode it natively). Everything here converts, not only Sound/: the host
    // player is the only audio output the vendor runtime offers, whatever directory the file
    // came from.
    ea::vector<ea::string> files;
    fs->ScanDir(files, resourceDir, "*.ogg", SCAN_FILES | SCAN_RECURSIVE);
    if (files.empty())
        return true;

    // ffmpeg rides the emsdk python as an imageio-ffmpeg wheel (a static binary per platform,
    // asked for its path through the module): the pipeline ships no codec of its own, and the
    // wheel install is a one-time step per machine. Resolved once per editor session.
    static ea::string ffmpeg;
    if (ffmpeg.empty())
    {
        ea::string output;
        const int exitCode = fs->SystemRun(owner_.ResolveEmsdkPython(), {"-c",
            "import imageio_ffmpeg, sys; sys.stdout.write(imageio_ffmpeg.get_ffmpeg_exe())"},
            output);
        const ea::string resolved = output.trimmed();
        if (exitCode != 0 || resolved.empty() || !fs->FileExists(resolved))
        {
            message = Format("The minigame package transcodes .ogg to .m4a for the host audio "
                "player, which needs ffmpeg, and locating it failed: {}. Install it once with "
                "'<emsdk-python> -m pip install imageio-ffmpeg'.", output);
            return false;
        }
        ffmpeg = resolved;
    }

    // AAC-LC at 96k: LC rather than HE because SBR smears the attack transients gun sounds
    // live on (and adds decoder startup delay); 96k matches the ogg q3-q4 the sources carry,
    // so the package size stays roughly neutral across the swap.
    unsigned long long bytesBefore = 0;
    unsigned long long bytesAfter = 0;
    for (const ea::string& file : files)
    {
        const ea::string source = resourceDir + file;
        const ea::string target = source.substr(0, source.length() - 4) + ".m4a";

        // Sizes are read through short-lived handles: an open handle would make the Delete
        // below fail on Windows (sharing violation) and the package would ship both formats.
        {
            File sourceHandle(owner_.context(), source, FILE_READ);
            bytesBefore += sourceHandle.IsOpen() ? sourceHandle.GetSize() : 0;
        }

        ea::string output;
        const int exitCode = fs->SystemRun(ffmpeg,
            {"-y", "-hide_banner", "-loglevel", "error", "-i", source,
             "-vn", "-map_metadata", "-1", "-c:a", "aac", "-profile:a", "aac_low",
             "-b:a", "96k", target},
            output);
        if (exitCode != 0 || !fs->FileExists(target))
        {
            message = Format("Transcoding '{}' to m4a failed (exit code {}): {}",
                source, exitCode, output);
            return false;
        }

        {
            File targetHandle(owner_.context(), target, FILE_READ);
            bytesAfter += targetHandle.IsOpen() ? targetHandle.GetSize() : 0;
        }
        if (!fs->Delete(source))
        {
            message = Format("Could not remove '{}' after transcoding; the package would ship "
                "both the ogg and the m4a.", source);
            return false;
        }
    }

    URHO3D_LOGINFO("[Build] Transcoded {} ogg file(s) to m4a for the host audio player: "
        "{} KB -> {} KB", files.size(), (bytesBefore + 1023) / 1024, (bytesAfter + 1023) / 1024);
    return true;
}

bool MinigameRuntimeStep::RenameForVendorCompatibility(
    ea::unordered_map<ea::string, ea::string>& vendorRenames, ea::string& message)
{
    auto* fs = owner_.context()->GetSubsystem<FileSystem>();
    const bool wechat = owner_.platform()->IsWeChat();
    if (wechat)
    {
        // The editor and package tests consume the same conservative file policy. Do not keep
        // a second whitelist here; independent regressions in the tests guard known rejected types.
        auto* cache = owner_.context()->GetSubsystem<ResourceCache>();
        const auto policy = cache->GetTempResource<JSONFile>("Build/wechat_file_policy.json");
        if (!policy || !policy->GetRoot()["readableExtensions"].IsArray())
        {
            message = "Missing or invalid EditorData/Build/wechat_file_policy.json.";
            return false;
        }
        ea::vector<ea::string> readableExtensions;
        for (const auto& extension : policy->GetRoot()["readableExtensions"].GetArray())
        {
            if (!extension.IsString() || extension.GetString().empty() || extension.GetString().front() != '.')
            {
                message = "Invalid extension in EditorData/Build/wechat_file_policy.json.";
                return false;
            }
            readableExtensions.push_back(extension.GetString());
        }
        if (ea::find(readableExtensions.begin(), readableExtensions.end(), ".bin") == readableExtensions.end())
        {
            message = "The WeChat file policy must allow the .bin fallback extension.";
            return false;
        }
        // Cooked names such as island.fbx.d/Models/island.mdl are engine resource names,
        // not portable host package paths. Give every resource a short, flat physical path;
        // the manifest preserves all logical names, including relative shader/prefab references.
        const ea::string& resourceDir = owner_.resourceDir();
        ea::vector<ea::string> files;
        fs->ScanDir(files, resourceDir, "*", SCAN_FILES | SCAN_RECURSIVE);
        ea::sort(files.begin(), files.end());
        if (!files.empty() && !fs->CreateDirsRecursive(resourceDir + "files"))
        {
            message = "Cannot create the WeChat resource storage directory.";
            return false;
        }
        const ea::string root = MinigameDataSubpackageName + "/";
        for (unsigned i = 0; i < files.size(); ++i)
        {
            const ea::string sourceExtension = GetExtension(files[i]);
            const ea::string extension = ea::find(readableExtensions.begin(), readableExtensions.end(), sourceExtension)
                != readableExtensions.end() ? sourceExtension : ".bin";
            const ea::string physical = Format("files/{:06}{}", i, extension);
            if (fs->FileExists(resourceDir + physical)
                || !fs->Rename(resourceDir + files[i], resourceDir + physical))
            {
                message = Format("Cannot stage WeChat resource '{}' as '{}'.", files[i], physical);
                return false;
            }
            vendorRenames[root + physical] = root + files[i];
        }
        // Remove only empty source directories, deepest first. Never recursively delete:
        // an unexpected remaining file must survive and cause the build to fail.
        ea::vector<ea::string> directories;
        fs->ScanDir(directories, resourceDir, "*", SCAN_DIRS | SCAN_RECURSIVE);
        ea::sort(directories.begin(), directories.end(),
            [](const ea::string& lhs, const ea::string& rhs) { return lhs.length() > rhs.length(); });
        for (const ea::string& directory : directories)
        {
            if (directory == "." || directory == ".." || directory.ends_with("/.")
                || directory.ends_with("/..") || directory == "files")
                continue;
            if (!fs->RemoveDir(resourceDir + directory, false))
            {
                message = Format("Cannot remove empty WeChat source directory '{}'.", directory);
                return false;
            }
        }
        URHO3D_LOGINFO("[Build] Mapped {} WeChat resources to flat package paths", files.size());
        return true;
    }
    const ea::string suffix = VendorRenameSuffix[0];

    // The whole assembled package is subject to the vendor filter, not only the data subpackage:
    // an unrecognized extension would be dropped wherever it sits. The bootstrap scripts and the
    // module pair are covered by the safe list, and the generated manifests do not exist yet, so
    // what is scanned here is exactly what the renames apply to. The returned map (package-
    // relative name after -> before) is what lets the manifest below tell a renamed file from
    // one that was born with the suffix - the file name alone cannot express that.
    ea::vector<ea::string> files;
    fs->ScanDir(files, owner_.outputDir(), "*", SCAN_FILES | SCAN_RECURSIVE);

    unsigned renamed = 0;
    for (const ea::string& file : files)
    {
        if (HasDouyinSafeExtension(file))
            continue;

        const ea::string from = owner_.outputDir() + file;
        const ea::string to = from + suffix;
        if (fs->FileExists(to))
        {
            message = Format("Cannot map '{}' to '{}': the destination already exists.", from, to);
            return false;
        }
        if (!fs->Rename(from, to))
        {
            message = Format("Could not rename '{}': the vendor file filter would drop it as is.", from);
            return false;
        }
        vendorRenames[file + suffix] = file;
        ++renamed;
    }

    if (renamed)
        URHO3D_LOGINFO("[Build] Renamed {} file(s) with the '{}' suffix: the vendor tool stages "
            "only the extensions it recognizes", renamed, suffix);
    return true;
}

bool MinigameRuntimeStep::WriteFileManifest(
    const ea::unordered_map<ea::string, ea::string>& vendorRenames, ea::string& message)
{
    auto* fs = owner_.context()->GetSubsystem<FileSystem>();
    const ea::string& resourceDir = owner_.resourceDir();

    // Every staged game file answers to the engine by its storage name under the data root
    // ("Data/..."), while it physically lives under the data subpackage; the manifest is the map
    // between the two, read synchronously by the runtime file layer. Sorted so the same input
    // produces the same manifest.
    ea::vector<ea::string> files;
    fs->ScanDir(files, resourceDir, "*", SCAN_FILES | SCAN_RECURSIVE);
    ea::sort(files.begin(), files.end());

    const ea::string root = MinigameDataSubpackageName + "/";
    ea::string text;
    text += "{\n";
    text += "  \"files\": [\n";
    for (unsigned i = 0; i < files.size(); ++i)
    {
        // RenameForVendorCompatibility appended the vendor suffix to every file whose extension
        // the tool would drop. The engine asks for the original name, so that is the manifest
        // key; the physical name rides along for the runtime file layer to open. The rename map
        // is keyed by the on-disk (renamed) package-relative name - the subpackage root plus
        // this entry as scanned.
        const ea::string packageRelative = MinigameDataSubpackageName + "/" + files[i];
        const bool renamed = vendorRenames.contains(packageRelative);
        const ea::string logical = renamed
            ? vendorRenames.at(packageRelative).substr(MinigameDataSubpackageName.length() + 1)
            : files[i];
        const ea::string path = resourceDir + files[i];
        File handle(owner_.context(), path, FILE_READ);
        if (!handle.IsOpen())
        {
            message = Format("Could not read '{}' while writing the file manifest.", path);
            return false;
        }
        ea::string entry = Format("    {{\"path\": \"{}\", \"size\": {}, \"root\": \"{}\"", logical,
            handle.GetSize(), root);
        if (renamed)
            entry += Format(", \"physical\": \"{}\"", files[i]);
        entry += "}";
        text += entry;
        text += i + 1 < files.size() ? ",\n" : "\n";
    }
    text += "  ],\n";
    // The remote channel stays empty: the vendor runtime downloads the package whole, nothing is
    // fetched at run time.
    text += "  \"remote\": {}\n";
    text += "}\n";

    return WriteTextFile(owner_.context(), owner_.outputDir() + "rbfx_files.json", text, message);
}

bool MinigameRuntimeStep::EnsureDataSubpackageEntry(ea::string& message)
{
    const ea::string& resourceDir = owner_.resourceDir();

    // Every vendor subpackage root must carry a game.js: the runtime executes it right after the
    // subpackage download completes, which is how the wasm subpackage hands the engine module
    // factory to the loading manager. The data subpackage ships files rather than code - the
    // engine reaches them through the file layer - so its entry does nothing at all, but a
    // missing one makes the developer tool reject the package (".../ should have game.js").
    if (!hasGameData_)
        return true;

    ea::string text;
    text += "// Every subpackage root must carry a game.js; the vendor runtime executes it once the\n";
    text += "// subpackage download finishes. This subpackage ships game data only - the engine reads\n";
    text += "// the files through the file layer - so there is nothing to run here.\n";
    return WriteTextFile(owner_.context(), resourceDir + "game.js", text, message);
}

bool MinigameRuntimeStep::WriteGameManifest(const ea::vector<ea::string>& wasmSubpackages,
    ea::string& message)
{
    const BuildPlatformData* platform = owner_.platform();

    // The vendor manifest: the runtime reads the orientation and the subpackage list from here.
    // Every subpackage physically present is listed - the engine ones were checked above, the data
    // one only when there is data to download.
    ea::vector<ea::string> subpackages = wasmSubpackages;
    if (hasGameData_)
        subpackages.push_back(MinigameDataSubpackageName);

    const ea::string orientation =
        platform->GetMinigameSettings().orientation_ == "landscape" ? "landscape" : "portrait";

    ea::string text;
    text += "{\n";
    text += "  \"deviceOrientation\": \"" + orientation + "\",\n";
    text += "  \"subPackages\": [\n";
    for (unsigned i = 0; i < subpackages.size(); ++i)
    {
        text += "    {\"name\": \"" + subpackages[i] + "\", \"root\": \"" + subpackages[i] + "/\"}";
        text += i + 1 < subpackages.size() ? ",\n" : "\n";
    }
    text += "  ]\n";
    text += "}\n";

    return WriteTextFile(owner_.context(), owner_.outputDir() + "game.json", text, message);
}

bool MinigameRuntimeStep::WriteProjectConfig(ea::string& message)
{
    // The developer tool reads this when the output directory is opened as a project; the runtime
    // never looks at it. The appid is the one piece the editor cannot derive, so it is whatever the
    // platform settings carry - the tool asks for it on import when it is empty.
    //
    // The "setting" block is not cosmetic: the vendor packer's compile step (byted-tma-pack) reads
    // project.config.json's setting.es6 to decide whether to transpile the bootstrap JS, and a
    // missing "setting" makes it dereference undefined and abort the preview/upload build with
    // "TypeError: Cannot read properties of undefined (reading 'es6')".
    //
    // es6 stays FALSE on purpose. The emscripten shell (MinigamePlayer.js) is modern JS that uses
    // optional chaining ("globalThis.document?.currentScript?.src", ES2020), but the vendor's
    // transpiler parses with a babylon old enough to choke on "?." - turning es6 on swaps the
    // undefined crash for "SyntaxError: Unexpected token" on that line. The Douyin minigame runtime
    // is a Chromium/V8 kernel that executes "?." natively, so no down-level transpile is wanted.
    const BuildPlatformData* platform = owner_.platform();

    ea::string text;
    text += "{\n";
    text += "  \"appid\": \"" + platform->GetMinigameSettings().appId_ + "\",\n";
    if (platform->IsWeChat())
    {
        text += "  \"compileType\": \"game\",\n";
        text += "  \"miniprogramRoot\": \"./\",\n";
        text += "  \"simulatorType\": \"wechat\",\n";
    }
    text += "  \"projectname\": \"" + platform->executableName_ + "\",\n";
    text += "  \"setting\": {\n";
    text += "    \"urlCheck\": false,\n";
    text += "    \"es6\": false,\n";
    text += "    \"postcss\": false,\n";
    text += "    \"minified\": false\n";
    text += "  }\n";
    text += "}\n";

    return WriteTextFile(owner_.context(), owner_.outputDir() + "project.config.json", text, message);
}

void MinigameRuntimeStep::ReportPackageSizes() const
{
    auto* fs = owner_.context()->GetSubsystem<FileSystem>();
    const ea::string& outputDir = owner_.outputDir();
    const unsigned long long totalBudget = owner_.platform()->IsWeChat() ? 30ull * 1024 * 1024 : TotalPackageBudget;

    // The main package is what the vendor runtime downloads before anything runs, so it is the one
    // with a budget worth watching; the subpackages stream on demand. Sizes are read back from the
    // output tree so the numbers describe the package rather than what the steps think they wrote.
    ea::vector<ea::string> rootFiles;
    fs->ScanDir(rootFiles, outputDir, "*", SCAN_FILES);
    unsigned long long mainPackage = 0;
    for (const ea::string& file : rootFiles)
    {
        File handle(owner_.context(), outputDir + file, FILE_READ);
        if (handle.IsOpen())
            mainPackage += handle.GetSize();
    }

    unsigned long long total = mainPackage;
    ea::vector<ea::string> subpackages;
    fs->ScanDir(subpackages, outputDir, "package_*", SCAN_DIRS);
    subpackages.erase(ea::remove_if(subpackages.begin(), subpackages.end(),
        [](const ea::string& name) { return name == "." || name == ".."; }), subpackages.end());
    ea::sort(subpackages.begin(), subpackages.end());
    for (const ea::string& name : subpackages)
    {
        const unsigned long long size = owner_.DirectorySize(outputDir + name);
        total += size;
        URHO3D_LOGINFO("[Build] Subpackage '{}': {} KB", name, (size + 1023) / 1024);
    }

    URHO3D_LOGINFO("[Build] Package sizes: main {} KB of {} KB budget, total {} KB of {} KB budget",
        (mainPackage + 1023) / 1024, MainPackageBudget / 1024,
        (total + 1023) / 1024, totalBudget / 1024);
    if (mainPackage > MainPackageBudget)
        URHO3D_LOGWARNING("[Build] The main package is over the vendor budget; move content into a "
            "subpackage or the upload will be rejected.");
    if (total > totalBudget)
        URHO3D_LOGWARNING("[Build] The whole package is over the vendor budget; the upload will be "
            "rejected until it shrinks.");
}

} // namespace Urho3D
