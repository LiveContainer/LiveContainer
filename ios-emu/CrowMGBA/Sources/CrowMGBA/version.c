/* Copyright (c) 2013-2016 Jeffrey Pfau
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */
// Stand-in for mGBA's CMake-generated src/core/version.c (from version.c.in), for the vendored 0.10.5 sources.
#include <mgba/core/version.h>

MGBA_EXPORT const char* const gitCommit = "0.10.5";
MGBA_EXPORT const char* const gitCommitShort = "0.10.5";
MGBA_EXPORT const char* const gitBranch = "0.10.5";
MGBA_EXPORT const int gitRevision = -1;
MGBA_EXPORT const char* const binaryName = "mgba";
MGBA_EXPORT const char* const projectName = "mGBA";
MGBA_EXPORT const char* const projectVersion = "0.10.5";
