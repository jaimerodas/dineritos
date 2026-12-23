# frozen_string_literal: true

require 'json'
require 'time'
require 'fileutils'

module CfdiCli
  # The requests that bin/cfdi presented to the SAT, in solicitudes.json of the folder of
  # the zips. The SAT takes minutes or days with one, so a run can end before the answer:
  # the next run goes on from this file. It is also the guard against asking twice for the
  # same days, which the SAT allows only twice, ever.
  #
  # A request is a hash: 'kind' (recibidos, emitidos, retenciones), 'from', 'to', 'id',
  # 'at', 'state' (waiting, done, empty, failed), 'documents', 'packages', and 'uploaded',
  # the packages that Dineritos has.
  class Requests
    def initialize(folder)
      @folder = folder
      @path = File.join(folder, 'solicitudes.json')
      @all = File.exist?(@path) ? JSON.parse(File.read(@path)) : []
    end

    def add(kind, from, to, id, now = Time.now)
      request = { 'kind' => kind, 'from' => from.to_s, 'to' => to.to_s, 'id' => id, 'at' => now.utc.iso8601,
                  'state' => 'waiting', 'packages' => [], 'uploaded' => [] }
      @all << request
      save
      request
    end

    def waiting(kind) = @all.find { |request| request['kind'] == kind && request['state'] == 'waiting' }

    # The request that already got an answer for these days.
    def answered(kind, from, to)
      @all.find do |request|
        request.values_at('kind', 'from',
                          'to') == [kind, from.to_s, to.to_s] && %w[done empty].include?(request['state'])
      end
    end

    # The zips that the SAT gave and Dineritos does not have yet.
    def pending
      @all.flat_map { |request| (request['packages'] - request['uploaded']).map { |package| [request, package] } }
    end

    def zip(package) = File.join(@folder, "#{package}.zip")

    def keep(package, bytes)
      FileUtils.mkdir_p(@folder)
      File.binwrite(zip(package), bytes)
    end

    def save
      FileUtils.mkdir_p(@folder)
      File.write(@path, "#{JSON.pretty_generate(@all)}\n")
    end
  end
end
