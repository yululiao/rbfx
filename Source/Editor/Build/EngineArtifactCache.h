// Copyright (c) 2026 the rbfx project.
// This work is licensed under the terms of the MIT license.
#pragma once

#include <EASTL/string.h>

namespace Urho3D
{
class Context;

/// Immutable-until-rebuilt snapshots of the minigame JS/wasm pair. The full signature is
/// checked as well as the directory hash; incomplete copies and corrupt payloads are misses.
class EngineArtifactCache
{
public:
    EngineArtifactCache(Context* context, const ea::string& root);
    ea::string Find(const ea::string& signature) const;
    bool Store(const ea::string& signature, const ea::string& source, ea::string& message) const;

private:
    ea::string Entry(const ea::string& signature) const;
    Context* context_{};
    ea::string root_;
};
}
