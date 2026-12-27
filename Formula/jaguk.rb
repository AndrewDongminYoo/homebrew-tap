class Jaguk < Formula
  desc "Trace a line of code to the coding agent session and prompt that wrote it"
  homepage "https://github.com/AndrewDongminYoo/jaguk"
  url "https://github.com/AndrewDongminYoo/jaguk/archive/refs/tags/v0.1.0.tar.gz"
  sha256 "b390e7a522d5b2095055953969dcaa04e2c2890574949e0ad6c84c10aa68c13f"
  license "MIT"
  head "https://github.com/AndrewDongminYoo/jaguk.git", branch: "main"

  depends_on "node"

  def install
    libexec.install "src", "package.json"
    (bin/"jaguk").write <<~SH
      #!/bin/sh
      exec "#{formula_opt_bin("node")}/node" --disable-warning=ExperimentalWarning "#{libexec}/src/cli.ts" "$@"
    SH
    pkgshare.install "integrations/claude-code/skills"
  end

  def caveats
    <<~EOS
      Try it on an invented project, without reading your transcripts:
        jaguk demo

      To let Claude Code use it, copy the skill:
        cp -R #{opt_pkgshare}/skills/jaguk ~/.claude/skills/
    EOS
  end

  test do
    assert_equal version.to_s, shell_output("#{bin}/jaguk --version").strip
    system bin/"jaguk", "demo", testpath/"demo"
    ENV["JAGUK_CLAUDE_DIR"] = testpath/"demo/claude"
    ENV["JAGUK_CODEX_DIR"] = testpath/"demo/codex"
    ENV["JAGUK_CACHE_DIR"] = testpath/"demo/cache"
    cd testpath/"demo/tea-timer" do
      assert_match "Add a pause button", shell_output("#{bin}/jaguk blame src/timer.ts")
    end
  end
end
