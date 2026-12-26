---
title: "Dotfiles"
description: "How this development environment is put together, and why."
---

Configuration for the machines I work on: Windows in front, Arch under WSL
behind it. Almost everything is installed by symlink from a checkout of this
repository, so there is no copy to drift — the file the editor reads is
usually the file in git. The exceptions are the GlazeWM configuration and
the settings.json of VS Code and Windows Terminal on Windows, which are
generated or merged.

The tool pages say what is installed. The notes say why the awkward parts are
the way they are.
