// Copyright (c) 2026 the rbfx project.
// This work is licensed under the terms of the MIT license.
// For a copy, see <https://opensource.org/licenses/MIT> or the accompanying LICENSE file.

#include "BuildTab.h"

#include "../Core/IniHelpers.h"
#include "../Core/WidgetHelpers.h"
#include "BuildSettings.h"
#include "BuildSystem.h"
#include "../Project/Project.h"

#include <Urho3D/Core/StringUtils.h>
#include <Urho3D/IO/FileSystem.h>

#include <EASTL/algorithm.h>

#include <IconFontCppHeaders/IconsFontAwesome6.h>

#include <cstdlib>

namespace Urho3D
{

namespace
{

/// ui.ini key of the platform this tab last showed.
const char* const SettingsKeyPlatform = "SelectedPlatform";

/// The ABIs an Android build can target. A closed list on purpose, matching the one
/// BuildSettings::Validate accepts: a free text field here can produce an abiFilters entry that
/// fails two minutes into a native gradle build, which is a worse place to learn about it.
const char* const AndroidAbis[] = { "arm64-v8a", "armeabi-v7a", "x86", "x86_64" };

/// Labels of the engine build modes, in EngineBuildMode order so the combo index is the enum value.
const char* const EngineBuildLabels[] = { "Do not compile", "Incremental build", "Rebuild from clean" };
constexpr unsigned NumEngineBuildLabels = sizeof(EngineBuildLabels) / sizeof(EngineBuildLabels[0]);

/// True when the named environment variable exists and is not empty. Only the name is ever shown:
/// the value of a content key or a keystore password does not belong on screen, in a log, or in a
/// generated file.
bool EnvironmentIsSet(const ea::string& name)
{
    if (name.empty())
        return false;
    const char* value = getenv(name.c_str());
    return value && *value;
}

void RenderEnvironmentStatus(const ea::string& name)
{
    if (name.empty())
        ui::TextWrapped("(no environment variable named, so the build falls back to whatever the "
            "engine was configured with)");
    else if (EnvironmentIsSet(name))
        ui::Text("%s: set", name.c_str());
    else
        ui::TextWrapped(ICON_FA_TRIANGLE_EXCLAMATION " %s is not set in the environment", name.c_str());
}

/// Whether a string list contains the value. Used for the ABI list and for the engine modules a
/// web-based platform leaves out.
bool Contains(const ea::vector<ea::string>& list, const ea::string& value)
{
    return ea::find_if(list.begin(), list.end(), [&value](const ea::string& entry) { return entry == value; })
        != list.end();
}

/// Combo over a closed string set, mirroring PathField's contract: it returns whether the value
/// changed, so callers feed it straight into Touch(). A leading defaultLabel entry (nullable) writes
/// back the empty string that means "use the platform default". Any stored value that is none of the
/// options is still listed as the selected row, so a hand-authored token stays visible and editable
/// instead of silently vanishing from the widget the moment it is opened.
bool ComboField(const char* label, ea::string& value, const ea::vector<ea::string>& options,
    const char* defaultLabel)
{
    const ea::string preview = value.empty()
        ? ea::string(defaultLabel ? defaultLabel : "(empty)")
        : value;

    if (!ui::BeginCombo(label, preview.c_str()))
        return false;

    bool changed = false;
    if (defaultLabel && ui::Selectable(defaultLabel, value.empty()))
    {
        value.clear();
        changed = true;
    }

    for (const ea::string& option : options)
    {
        if (ui::Selectable(option.c_str(), option == value))
        {
            value = option;
            changed = true;
        }
    }

    // The stored value is outside the presets: show it selected so the combo never lies about what
    // Build.json holds. Clicking it is intentionally a no-op.
    if (!value.empty() && !Contains(options, value))
        ui::Selectable(value.c_str(), true);

    ui::EndCombo();
    return changed;
}

} // namespace

void Build_BuildTab(Context* context, Project* project)
{
    const auto tab = MakeShared<BuildTab>(context);
    project->AddTab(tab);

    // Not opened by default: a project is built a handful of times a day, and a panel that is empty
    // the rest of the time takes height away from the scene view. The menu entry has to be
    // subscribed from here rather than drawn by the tab, because a closed tab draws nothing. The
    // receiver is the tab itself, which is what drops the subscription when the project closes.
    project->OnRenderProjectMenu.Subscribe(tab.Get(), [self = tab.Get()]
    {
        if (ui::MenuItem(ICON_FA_HAMMER " Build"))
            self->Focus();
    });
}

BuildTab::BuildTab(Context* context)
    : EditorTab(context, "Build", "e4b0a7c6-9d13-4f85-b2a7-6c08fd31e549", EditorTabFlag::None,
          EditorTabPlacement::DockBottom)
{
}

void BuildTab::RenderContent()
{
    auto* project = GetProject();
    auto* settings = project ? project->GetBuildSettings() : nullptr;
    auto* build = project ? project->GetBuildSystem() : nullptr;
    if (!settings || !build)
        return;

    BuildPlatformData* platform = ResolvePlatform(settings);
    if (!platform)
    {
        ui::TextWrapped("This project has no build platforms. Add one to '%s' and reopen this tab.",
            settings->GetFilePath().c_str());
        return;
    }

    ui::Text("Build a self contained, runnable copy of the game. Everything below is stored in '%s'.",
        settings->GetFilePath().c_str());

    if (ui::BeginCombo("Platform", platform->name_.c_str()))
    {
        for (const BuildPlatformData& candidate : settings->GetPlatforms())
        {
            if (ui::Selectable(candidate.name_.c_str(), candidate.name_ == platform->name_))
            {
                selectedPlatform_ = candidate.name_;
                validationCountdown_ = 0;
            }
        }
        ui::EndCombo();
    }

    // A build in flight reads the platform from memory, and a read only project must not gain files
    // from being looked at; both lock the same widgets.
    const bool readOnly = project->GetFlags().Test(ProjectFlag::ReadOnly);
    auto* fs = GetSubsystem<FileSystem>();

    const ea::string outputDir = platform->ResolveOutputDir(project->GetProjectPath());
    ui::Text("Output: %s", outputDir.c_str());

    {
        const bool building = build->IsBuilding();
        const ea::string executable = outputDir + platform->executableName_ + GetExecutableSuffix();

        ui::BeginDisabled(building || readOnly);
        if (ui::Button(ICON_FA_HAMMER " Build"))
        {
            // False only when no platform of that name exists or a build is already running, neither
            // of which this button can reach; the reason is in the log if it ever happens.
            build->BuildNow(platform->name_);
        }
        ui::EndDisabled();

        ui::SameLine();
        ui::BeginDisabled(!building);
        if (ui::Button(ICON_FA_BAN " Cancel"))
            build->Cancel();
        ui::EndDisabled();
        if (ui::IsItemHovered())
            ui::SetTooltip("Stop after the stage that is running now; a tool that already started is "
                "allowed to finish so that no half written file is left behind");

        ui::SameLine();
        ui::BeginDisabled(!fs->DirExists(outputDir));
        if (ui::Button(ICON_FA_FOLDER_OPEN " Open Output"))
            fs->SystemOpen(outputDir);
        ui::EndDisabled();

        if (!platform->IsAndroid() && !platform->IsMinigame())
        {
            ui::SameLine();
            if (platform->IsWeb())
            {
                // A page is not something to launch but to serve: the script starts a local server
                // and opens the browser as soon as it is listening.
                const ea::string serve = outputDir + "serve.py";
                ui::BeginDisabled(building || !fs->FileExists(serve));
                if (ui::Button(ICON_FA_PLAY " Run"))
                    fs->SystemRunAsync(build->ResolveEmsdkPython(), { serve });
                ui::EndDisabled();
                if (ui::IsItemHovered())
                    ui::SetTooltip("Serve the package that is currently in the output directory "
                        "and open it in the browser");
            }
            else
            {
                ui::BeginDisabled(building || !fs->FileExists(executable));
                if (ui::Button(ICON_FA_PLAY " Run"))
                    fs->SystemRunAsync(executable, {});
                ui::EndDisabled();
                if (ui::IsItemHovered())
                    ui::SetTooltip("Launch the game that is currently in the output directory");
            }
        }
    }

    ui::Separator();

    ui::BeginDisabled(build->IsBuilding() || readOnly);
    RenderPackageOptions(*platform);
    RenderTextureCompressionOptions(*platform);
    if (platform->IsAndroid())
        RenderAndroidOptions(*platform);
    if (platform->IsWeb())
        RenderWebOptions(*platform);
    if (platform->IsMinigame())
        RenderMinigameOptions(*platform);
    if (platform->IsWebBased())
        RenderEngineModuleOptions(*platform);
    ui::EndDisabled();

    RenderStatus(platform, settings, project);

    if (dirty_)
    {
        // Written on every change rather than when the tab closes: `Editor --build` reads the same
        // file, and a platform that only exists in the memory of the editor is a build that quietly
        // ignores what was just configured.
        if (!settings->SaveFile(settings->GetFilePath()))
            ui::TextWrapped(ICON_FA_TRIANGLE_EXCLAMATION " Could not write '%s'; the changes above "
                "will be lost when the project closes.", settings->GetFilePath().c_str());
        dirty_ = false;
        validationCountdown_ = 0;
    }
}

BuildPlatformData* BuildTab::ResolvePlatform(BuildSettings* settings)
{
    BuildPlatformData* platform = settings->FindPlatformMutable(selectedPlatform_);
    if (platform)
        return platform;

    // The persisted name is allowed to be stale, because platforms are renamed or trimmed in the file
    // between sessions. Falling back to the first platform beats drawing nothing; the choice is kept
    // for this session only, so a name that came back later is honoured again.
    auto& platforms = settings->GetMutablePlatforms();
    if (platforms.empty())
        return nullptr;
    platform = &platforms.front();
    selectedPlatform_ = platform->name_;
    return platform;
}

void BuildTab::RenderPackageOptions(BuildPlatformData& platform)
{
    Touch(ui::InputText("Executable name", &platform.executableName_));
    if (ui::IsItemHovered())
        ui::SetTooltip("File name of the shipped game, without the platform suffix");

    Touch(PathField("Output directory", platform.outputDir_, PathFieldKind::Directory, nullptr,
        "Absolute, or relative to the project folder. It is emptied at the start of "
            "every build, so point it at a directory the build owns"));

    ui::BeginDisabled(platform.IsMinigame());
    Touch(ui::Checkbox("Pack resources into .pak files", &platform.packData_));
    ui::EndDisabled();
    if (platform.IsMinigame() && ui::IsItemHovered())
        ui::SetTooltip("Minigame packages serve loose files only: the runtime's single synchronous "
            "file API reads the package directory directly, which a .pak archive cannot satisfy");
    ui::Indent();
    ui::BeginDisabled(!platform.packData_);
    Touch(ui::Checkbox("Compress packages", &platform.compressPackages_));
    ui::EndDisabled();
    ui::Unindent();

    Touch(ui::Checkbox("Encrypt Lua scripts", &platform.encryptScripts_));
    ui::Indent();
    ui::BeginDisabled(!platform.encryptScripts_);
    Touch(ui::InputText("Script key environment variable", &platform.scriptKeyEnvVar_));
    if (ui::IsItemHovered())
        ui::SetTooltip("Named, never stored: the 64 hex character key is read from the environment "
            "at build time, and the runtime reads the same variable");
    RenderEnvironmentStatus(platform.scriptKeyEnvVar_);
    ui::EndDisabled();
    ui::Unindent();

    ui::BeginDisabled(platform.IsMinigame());
    Touch(ui::Checkbox("Run the game when the build finishes", &platform.autoRunAfterBuild_));
    ui::EndDisabled();
    if (platform.IsMinigame() && ui::IsItemHovered())
        ui::SetTooltip("The output is a vendor package; open the output directory with the vendor's "
            "developer tool to play it");

    ui::Separator();
    Touch(PathField("Engine binaries", platform.engineBin_, PathFieldKind::Directory));
    Touch(PathField("Engine data", platform.engineData_, PathFieldKind::Directory));
    ui::TextWrapped("Both point at an engine you built yourself. A missing host file is reported "
        "together with the command that produces it, or compiled by the build itself when 'Compile "
        "engine host' below is on.");

    // Android hides the selector rather than disabling it: its gradle project compiles the engine
    // on its own, so the choice would be dead weight on screen.
    if (!platform.IsAndroid())
    {
        const int current = static_cast<int>(platform.engineBuild_);
        if (ui::BeginCombo("Compile engine host", EngineBuildLabels[current]))
        {
            for (int i = 0; i < static_cast<int>(NumEngineBuildLabels); ++i)
            {
                if (ui::Selectable(EngineBuildLabels[i], i == current))
                {
                    platform.engineBuild_ = static_cast<EngineBuildMode>(i);
                    Touch(true);
                }
            }
            ui::EndCombo();
        }
        if (ui::IsItemHovered())
            ui::SetTooltip("Whether the build compiles the C++ engine host into the CMake build "
                "tree above the engine binaries. Incremental reuses whatever is still up to date; "
                "Rebuild cleans the host's previous products first");
    }
}

void BuildTab::RenderAndroidOptions(BuildPlatformData& platform)
{
    AndroidBuildSettings& android = platform.android_;

    if (!ui::CollapsingHeader(ICON_FA_MOBILE_SCREEN_BUTTON " Android", ImGuiTreeNodeFlags_DefaultOpen))
        return;

    Touch(ui::InputText("Application id", &android.applicationId_));
    Touch(ui::InputInt("Version code", &android.versionCode_));
    Touch(ui::InputText("Version name", &android.versionName_));
    Touch(ui::InputInt("Minimum SDK", &android.minSdk_));
    Touch(ui::InputInt("Target SDK", &android.targetSdk_));
    Touch(ui::InputText("Screen orientation", &android.orientation_));
    Touch(PathField("Launcher icon", android.icon_, PathFieldKind::File, "png",
        "Path to a png; empty keeps the icon the engine template ships with"));

    if (ui::TreeNodeEx("ABIs", ImGuiTreeNodeFlags_DefaultOpen))
    {
        ui::TextWrapped("An ABI the engine was not configured for fails in the native build rather "
            "than at install time.");
        for (const char* abi : AndroidAbis)
        {
            bool enabled = Contains(android.abis_, abi);
            if (!ui::Checkbox(abi, &enabled))
                continue;

            Touch(true);
            const auto iter = ea::find_if(android.abis_.begin(), android.abis_.end(),
                [abi](const ea::string& entry) { return entry == abi; });
            if (enabled && iter == android.abis_.end())
                android.abis_.push_back(abi);
            else if (!enabled && iter != android.abis_.end())
                android.abis_.erase(iter);
        }
        ui::TreePop();
    }

    ui::Separator();
    Touch(ui::InputText("Keystore path environment variable", &android.keystoreEnvVar_));
    RenderEnvironmentStatus(android.keystoreEnvVar_);
    Touch(ui::InputText("Keystore key alias environment variable", &android.keystoreAliasEnvVar_));
    ui::TextWrapped("Both passwords follow the naming rule of the generated project: the variable "
        "above with _PASSWORD appended. Nothing is written into the generated gradle files but the "
        "names.");
}

void BuildTab::RenderWebOptions(BuildPlatformData& platform)
{
    if (!ui::CollapsingHeader(ICON_FA_GLOBE " Web", ImGuiTreeNodeFlags_DefaultOpen))
        return;

    RenderEmsdkRootField(platform);
}

void BuildTab::RenderMinigameOptions(BuildPlatformData& platform)
{
    MinigameBuildSettings& douyin = platform.GetMinigameSettings();

    if (!ui::CollapsingHeader(platform.IsWeChat() ? ICON_FA_GAMEPAD " WeChat" : ICON_FA_GAMEPAD " Douyin",
        ImGuiTreeNodeFlags_DefaultOpen))
        return;

    // A closed list on purpose: the vendor runtime takes these two values and nothing else, and a
    // typo caught here beats a package rejected by the upload tool.
    const char* const orientations[] = {"portrait", "landscape"};
    const int current = douyin.orientation_ == "landscape" ? 1 : 0;
    if (ui::BeginCombo("Device orientation", orientations[current]))
    {
        for (int i = 0; i < 2; ++i)
        {
            if (ui::Selectable(orientations[i], i == current))
            {
                douyin.orientation_ = orientations[i];
                Touch(true);
            }
        }
        ui::EndCombo();
    }
    if (ui::IsItemHovered())
        ui::SetTooltip("The fixed screen orientation of the whole game; the vendor runtime reads "
            "it from game.json");

    if (platform.IsWeChat())
    {
        Touch(ui::Checkbox("EmscriptenGLX", &douyin.emscriptenGLX_));
        if (ui::IsItemHovered())
            ui::SetTooltip("Batch GL calls on supported WeChat devices. First build downloads the WeChat library. "
                "Other devices and developer tools use WebGL2.");
    }
    Touch(ui::InputText("Application id", &douyin.appId_));
    if (ui::IsItemHovered())
        ui::SetTooltip("The appid from this platform's developer console, written into "
            "project.config.json; may stay empty until the game is registered");

    ui::Separator();
    RenderEmsdkRootField(platform);

    ui::TextWrapped("Open the output directory with the %s developer tool to preview and upload it.",
        platform.IsWeChat() ? "WeChat" : "Douyin");
}

void BuildTab::RenderEngineModuleOptions(BuildPlatformData& platform)
{
    if (!ui::CollapsingHeader(ICON_FA_CUBE " Engine modules", ImGuiTreeNodeFlags_DefaultOpen))
        return;

    // Web and Douyin share the list because both compile the same wasm module. Only the entries of
    // GetEngineModules have a checkbox; a name a hand-edited Build.json invented is ignored, both
    // here and by the build.
    const auto& modules = GetEngineModules();
    ea::vector<ea::string>& disabled = platform.disabledEngineModules_;

    unsigned disabledCount = 0;
    for (const EngineModuleInfo& module : modules)
    {
        if (Contains(disabled, module.name_))
            ++disabledCount;
    }

    if (disabledCount == 0)
        ui::TextWrapped("All listed subsystems are selected for the wasm module.");
    else
        ui::TextWrapped(ICON_FA_TRIANGLE_EXCLAMATION " %u of %u subsystems are left out of the engine.",
            disabledCount, static_cast<unsigned>(modules.size()));
    if (!platform.IsMinigame())
        ui::TextWrapped("Changing the selection reconfigures and recompiles the engine on the next build.");

    if (platform.IsMinigame())
        ui::TextWrapped("Previously built module configurations are cached across projects. "
            "Do not compile reuses a matching snapshot; a new configuration compiles once. "
            "Use Incremental or Rebuild after changing engine sources to refresh the snapshot.");

    for (const EngineModuleInfo& module : modules)
    {
        bool enabled = !Contains(disabled, module.name_);
        const bool changed = ui::Checkbox(module.label_.c_str(), &enabled);
        if (ui::IsItemHovered())
            ui::SetTooltip("%s", module.description_.c_str());
        if (!changed)
            continue;

        Touch(true);
        // A pressed checkbox hands back the state it just switched to: an unchecked module joins
        // the disabled list, a re-checked one leaves it; the list holds every name at most once.
        const auto iter = ea::find_if(disabled.begin(), disabled.end(),
            [&module](const ea::string& entry) { return entry == module.name_; });
        if (!enabled && iter == disabled.end())
            disabled.push_back(module.name_);
        else if (enabled && iter != disabled.end())
            disabled.erase(iter);
    }
}

void BuildTab::RenderEmsdkRootField(BuildPlatformData& platform)
{
    Touch(PathField("Emsdk root", platform.emsdkRoot_, PathFieldKind::Directory, nullptr,
        "Your emsdk directory, where the build finds file_packager.py. Empty tries the emsdk "
        "environment variables first and then the CMake cache of the engine build tree"));
}

void BuildTab::RenderTextureCompressionOptions(BuildPlatformData& platform)
{
    TextureCompressionSettings& tc = platform.textureCompression_;

    if (!ui::CollapsingHeader(ICON_FA_IMAGE " Texture compression", ImGuiTreeNodeFlags_DefaultOpen))
        return;

    Touch(ui::Checkbox("Compress textures for the target platform", &tc.enabled_));
    if (ui::IsItemHovered())
        ui::SetTooltip("Off by default. When on, the build converts staged textures to a GPU compressed "
            "format with the offline PVRTexTool and ships those instead of the png/jpg sources");

    ui::Indent();
    ui::BeginDisabled(!tc.enabled_);

    // An empty format means "use the platform default", which is not obvious to edit. Resolving it
    // into the fields keeps the widgets honest; the build resolves the same defaults anyway, so a
    // platform that never touched these fields still compresses with the right format.
    if (tc.enabled_)
        tc = platform.GetEffectiveTextureCompression();

    // Only the formats this platform's runtime can actually sample are offered. A token the loader
    // does not map cooks a texture that then fails to load at runtime, so the mobile list stays short
    // on purpose: ASTC, EAC_RG11 and ETC2_RGB8A1 are not wired into the Diligent backend yet.
    const bool mobile = platform.IsAndroid() || platform.IsWebBased();
    const ea::vector<ea::string> noAlphaFormats = mobile ? ea::vector<ea::string>{"ETC2_RGB"}
                                                         : ea::vector<ea::string>{"BC1"};
    const ea::vector<ea::string> alphaFormats = mobile ? ea::vector<ea::string>{"ETC2_RGBA"}
                                                       : ea::vector<ea::string>{"BC3", "BC2"};
    const ea::vector<ea::string> normalFormats = mobile ? ea::vector<ea::string>{"ETC2_RGBA"}
                                                        : ea::vector<ea::string>{"BC5", "BC4"};
    const ea::vector<ea::string> containers = mobile ? ea::vector<ea::string>{"ktx"}
                                                     : ea::vector<ea::string>{"dds"};

    Touch(ComboField("Color format (no alpha)", tc.colorFormatNoAlpha_, noAlphaFormats,
        "(platform default)"));
    if (ui::IsItemHovered())
        ui::SetTooltip("Color textures without an alpha channel. Desktop BC1, mobile and web ETC2_RGB");

    Touch(ComboField("Color format (alpha)", tc.colorFormatAlpha_, alphaFormats,
        "(platform default)"));
    if (ui::IsItemHovered())
        ui::SetTooltip("Color textures with a meaningful alpha channel. Desktop BC3 (BC2 is 4-bit "
            "index alpha), mobile and web ETC2_RGBA");

    Touch(ComboField("Normal map format", tc.normalFormat_, normalFormats, "(platform default)"));
    if (ui::IsItemHovered())
        ui::SetTooltip(mobile
            ? "Normal maps. Diligent has no two-channel mobile or web format, so these fall back to "
              "ETC2_RGBA there"
            : "Normal maps. BC5 keeps both channels; BC4 is single-channel. Encoded linear");

    Touch(ComboField("Container", tc.container_, containers, "(platform default)"));
    if (ui::IsItemHovered())
        ui::SetTooltip("Wrapper and extension of the cooked files. Desktop dds, mobile and web ktx");

    // Quality is the one field PVRTexTool lets you go past the presets on, so keep a hand-write
    // hatch beside the dropdown instead of locking the user to three tokens.
    const ea::vector<ea::string> qualityPresets = {"etcslow", "etcmedium", "etcfast"};
    const bool presetQuality = tc.quality_.empty() || Contains(qualityPresets, tc.quality_);
    if (qualityCustom_ || !presetQuality)
    {
        Touch(ui::InputText("Quality (custom)", &tc.quality_));
        if (ui::IsItemHovered())
            ui::SetTooltip("Free-form PVRTexTool -q token; empty uses the tool default");
        if (ui::SmallButton("Pick a preset..."))
            qualityCustom_ = false;
    }
    else
    {
        Touch(ComboField("Quality", tc.quality_, qualityPresets, "(tool default)"));
        if (ui::IsItemHovered())
            ui::SetTooltip("PVRTexTool -q preset; empty uses the tool default. Note: this token only "
                "moves encoder effort and quality, it never changes the compressed file size");
        if (ui::SmallButton("Type a custom token..."))
            qualityCustom_ = true;
    }

    Touch(ui::Checkbox("Generate mipmaps", &tc.mipmaps_));

    ui::EndDisabled();
    ui::Unindent();
}

void BuildTab::RenderStatus(BuildPlatformData* platform, BuildSettings* settings, Project* project)
{
    auto* build = project->GetBuildSystem();
    ui::Separator();

    // Validating costs a handful of file system stats and an environment read, which is not
    // something to do per frame; eight frames is fast enough that a change shows up immediately.
    if (validationCountdown_ == 0)
    {
        validationCountdown_ = 8;
        settings->Validate(*platform, validationErrors_);
    }
    else
        --validationCountdown_;

    if (build->IsBuilding())
    {
        const ea::string overlay = Format("{}: {}", build->GetStageName(), build->GetPlatformName());
        ui::ProgressBar(build->GetProgress(), ImVec2{ 200.0f, 0.0f }, overlay.c_str());
        ui::TextWrapped("The build runs between frames, so this window stays usable; every stage is "
            "written to the Console tab under the [Build] prefix.");
        return;
    }

    const auto& errors = build->GetErrors();
    if (!errors.empty())
    {
        ui::Text(ICON_FA_TRIANGLE_EXCLAMATION " The last build of '%s' failed:",
            build->GetPlatformName().c_str());
        for (const ea::string& error : errors)
            ui::TextWrapped("- %s", error.c_str());
    }
    else if (!build->GetPlatformName().empty())
    {
        ui::Text(ICON_FA_CIRCLE_CHECK " Last build of '%s' finished into %s",
            build->GetPlatformName().c_str(), build->GetOutputDir().c_str());
    }

    if (!validationErrors_.empty())
    {
        ui::Text(ICON_FA_TRIANGLE_EXCLAMATION " '%s' cannot be built yet:", platform->name_.c_str());
        for (const ea::string& error : validationErrors_)
            ui::TextWrapped("- %s", error.c_str());
    }
}

void BuildTab::Touch(bool widgetChanged)
{
    if (widgetChanged)
        dirty_ = true;
}

void BuildTab::WriteIniSettings(ImGuiTextBuffer& output)
{
    BaseClassName::WriteIniSettings(output);
    WriteStringToIni(output, SettingsKeyPlatform, selectedPlatform_);
}

void BuildTab::ReadIniSettings(const char* line)
{
    BaseClassName::ReadIniSettings(line);
    if (const auto value = ReadStringFromIni(line, SettingsKeyPlatform))
        selectedPlatform_ = *value;
}

} // namespace Urho3D
