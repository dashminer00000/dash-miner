#pragma once

// Pearl shares stay off until a device hash matches a CPU reference on one fixed header.
// This build has no matched vector, so it does not submit Pearl work.

inline bool pearl_reference_matched()
{
    return false;
}

inline const char* pearl_block_reason()
{
    return "pearl reference is not matched, no share is sent";
}
