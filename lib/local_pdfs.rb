# frozen_string_literal: true

require 'fileutils'
require 'rack/utils'

module Dineritos
  # Where the PDFs and the XML of the tax documents go when no bucket is set: the calls the
  # app makes on S3, over one directory. `presigned_url` is the app's own /pdfs route.
  class LocalPdfs
    def initialize(dir)
      @dir = dir
    end

    # S3 also takes a content type. A file on disk has none: /pdfs reads the extension.
    def put(key, path, **)
      dest = File.join(@dir, key)
      FileUtils.mkdir_p(File.dirname(dest))
      FileUtils.cp(path, dest)
    end

    # As S3, a missing file raises S3::Error.
    def get(key) = File.binread(path(key) || raise(S3::Error, "No hay #{key}"))

    def list(prefix)
      Dir.glob(File.join(@dir, prefix, '*.pdf')).map do |file|
        stat = File.stat(file)
        { key: file.delete_prefix("#{@dir}/"), size: stat.size, last_modified: stat.mtime }
      end
    end

    def presigned_url(key) = "/pdfs/#{Rack::Utils.escape_path(key)}"

    def delete_prefix(prefix) = FileUtils.rm_rf(File.join(@dir, prefix))

    # The file for a key, or nil when it is missing or outside the directory.
    def path(key)
      file = File.expand_path(key, @dir)
      file if file.start_with?("#{@dir}/") && File.file?(file)
    end
  end
end
