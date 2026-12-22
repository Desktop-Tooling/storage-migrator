class StorageMigrator < Formula
  desc "Cross-drive 3-stage hash deduplicator, app-schema classifier, and migration planner"
  homepage "https://github.com/Desktop-Tooling/storage-migrator"
  version "0.1.0"
  license "MIT"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/Desktop-Tooling/storage-migrator/releases/download/v#{version}/storage-migrator-#{version}-macos-arm64.zip"
      sha256 "REPLACE_WITH_SHA256_MACOS_ARM64"
    end
  end

  on_linux do
    url "https://github.com/Desktop-Tooling/storage-migrator/releases/download/v#{version}/storage-migrator-#{version}-linux-x64.zip"
    sha256 "REPLACE_WITH_SHA256_LINUX_X64"
  end

  def install
    bin.install "storage-migrator"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/storage-migrator version")
  end
end
