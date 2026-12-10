// Copyright (c) 2026 the rbfx project.
// This work is licensed under the terms of the MIT license.
#include "EngineArtifactCache.h"

#include <Urho3D/Core/Context.h>
#include <Urho3D/Core/StringUtils.h>
#include <Urho3D/IO/File.h>
#include <Urho3D/IO/FileSystem.h>
#include <Urho3D/Math/StringHash.h>

namespace Urho3D
{
namespace
{
constexpr const char* Artifacts[] = {"MinigamePlayer.js", "MinigamePlayer.wasm"};
}

EngineArtifactCache::EngineArtifactCache(Context* context, const ea::string& root)
    : context_(context), root_(AddTrailingSlash(root))
{
}

ea::string EngineArtifactCache::Entry(const ea::string& signature) const
{
    return root_ + StringHash(signature).ToString() + "/";
}

ea::string EngineArtifactCache::Find(const ea::string& signature) const
{
    const ea::string dir = Entry(signature);
    File manifest(context_, dir + "complete", FILE_READ);
    if (!manifest.IsOpen() || manifest.ReadString() != signature)
        return {};
    for (const char* name : Artifacts)
    {
        if (manifest.GetSize() - manifest.GetPosition() < 8)
            return {};
        const unsigned size = manifest.ReadUInt();
        const unsigned checksum = manifest.ReadUInt();
        File artifact(context_, dir + name, FILE_READ);
        if (!artifact.IsOpen() || !size || artifact.GetSize() != size || artifact.GetChecksum() != checksum)
            return {};
    }
    return manifest.IsEof() ? dir : ea::string{};
}

bool EngineArtifactCache::Store(const ea::string& signature, const ea::string& source, ea::string& message) const
{
    auto* fs = context_->GetSubsystem<FileSystem>();
    const ea::string dir = Entry(signature);
    if (!fs->CreateDirsRecursive(dir))
    {
        message = Format("Cannot create engine artifact cache '{}'", dir);
        return false;
    }
    // Remove the completion marker before touching either file. A failed/interrupted copy must
    // never expose a new JS file with an old wasm file, even when replacing an existing entry.
    if (fs->FileExists(dir + "complete") && !fs->Delete(dir + "complete"))
    {
        message = Format("Cannot invalidate engine artifact cache '{}'", dir);
        return false;
    }
    unsigned sizes[2]{}, checksums[2]{};
    for (unsigned i = 0; i < 2; ++i)
    {
        const ea::string from = AddTrailingSlash(source) + Artifacts[i];
        File input(context_, from, FILE_READ);
        if (!input.IsOpen() || !(sizes[i] = input.GetSize()))
        {
            message = Format("Cannot cache missing or empty engine artifact '{}'", from);
            return false;
        }
        checksums[i] = input.GetChecksum();
        input.Close();
        if (!fs->Copy(from, dir + Artifacts[i]))
        {
            message = Format("Cannot copy engine artifact '{}' into '{}'", from, dir);
            return false;
        }
    }
    File manifest(context_, dir + "complete", FILE_WRITE);
    bool ok = manifest.IsOpen() && manifest.WriteString(signature);
    for (unsigned i = 0; i < 2 && ok; ++i)
        ok = manifest.WriteUInt(sizes[i]) && manifest.WriteUInt(checksums[i]);
    manifest.Close();
    if (!ok || Find(signature).empty())
    {
        fs->Delete(dir + "complete");
        message = Format("Cannot verify engine artifact cache '{}'", dir);
        return false;
    }
    return true;
}
}
