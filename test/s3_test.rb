# frozen_string_literal: true

require 'test_helper'
require 'net/http'
require 'tempfile'

class S3Test < Minitest::Test
  include TestHelpers

  # Same shape as the FakeHttp in openai_client_test.rb.
  class FakeHttp
    attr_accessor :use_ssl, :read_timeout

    def initialize(response)
      @response = response
    end

    def request(_req)
      @response
    end
  end

  class FakeTransport
    attr_reader :uri, :body, :headers
    attr_writer :get_response, :post_response

    def put(uri, body, headers)
      @uri = uri
      @body = body
      @headers = headers
      :ok
    end

    def get(uri, headers)
      @uri = uri
      @headers = headers
      @get_response.is_a?(Array) ? @get_response.shift : @get_response
    end

    def post(uri, body, headers)
      posts << [uri.to_s, body, headers]
      @post_response || '<DeleteResult/>'
    end

    def posts = @posts ||= []
  end

  AWS_KEY_ID = 'AKIAIOSFODNN7EXAMPLE'
  AWS_SECRET = 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY'
  EMPTY_SHA256 = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'

  def aws_docs_client
    client = Dineritos::S3.new(endpoint: 's3.amazonaws.com', bucket: 'examplebucket',
                               key_id: AWS_KEY_ID, key: AWS_SECRET, region: 'us-east-1')
    client.now = -> { Time.utc(2013, 5, 24) }
    client
  end

  def s3(now: Time.utc(2026, 9, 5, 14, 30, 5), path_style: false)
    client = Dineritos::S3.new(endpoint: 's3.us-west-004.backblazeb2.com', bucket: 'my-bucket',
                               key_id: 'KEYID', key: 'SECRET')
    client.now = -> { now }
    client.path_style = path_style
    client
  end

  # Vector: "Authenticating Requests: Using Query Parameters", example 1.
  def test_presigned_url_matches_aws_query_parameter_vector
    url = aws_docs_client.presigned_url('test.txt', expires_in: 86_400)

    assert_equal 'https://examplebucket.s3.amazonaws.com/test.txt?' \
                 'X-Amz-Algorithm=AWS4-HMAC-SHA256&' \
                 'X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request&' \
                 'X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host&' \
                 'X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404',
                 url
  end

  # Vector: "Signature Calculations for the Authorization Header", GET Object example.
  def test_header_signature_matches_aws_get_object_vector
    client = aws_docs_client
    headers = { 'host' => 'examplebucket.s3.amazonaws.com',
                'range' => 'bytes=0-9',
                'x-amz-content-sha256' => EMPTY_SHA256,
                'x-amz-date' => '20130524T000000Z' }
    request = client.send(:canonical_request, 'GET', '/test.txt', '', headers, EMPTY_SHA256)
    signature = client.send(:signature, client.send(:string_to_sign, '20130524T000000Z', request),
                            '20130524')

    assert_equal 'f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41', signature
  end

  def test_space_in_key_is_encoded_as_percent_20
    url = s3.presigned_url('accounts/AMEX/AMEX 2508.pdf')

    assert_includes url, 'https://my-bucket.s3.us-west-004.backblazeb2.com/accounts/AMEX/AMEX%202508.pdf?'
    refute_includes url, '+'
  end

  def test_path_style_puts_the_bucket_in_the_path
    url = s3(path_style: true).presigned_url('accounts/AMEX/AMEX 2508.pdf')

    assert_includes url, 'https://s3.us-west-004.backblazeb2.com/my-bucket/accounts/AMEX/AMEX%202508.pdf?'
  end

  # The signature in the URL must be the one a canonical request built with %20 produces:
  # if the path and the canonical URI ever disagreed, S3 would reject the download.
  def test_space_in_key_signature_is_derived_from_the_percent_20_canonical_uri
    client = s3
    url = client.presigned_url('accounts/AMEX/AMEX 2508.pdf')
    query, signature = url.split('?').last.split('&X-Amz-Signature=')
    request = client.send(:canonical_request, 'GET',
                          '/accounts/AMEX/AMEX%202508.pdf', query,
                          { 'host' => 'my-bucket.s3.us-west-004.backblazeb2.com' }, 'UNSIGNED-PAYLOAD')
    expected = client.send(:signature,
                           client.send(:string_to_sign, '20260905T143005Z', request), '20260905')

    assert_equal expected, signature
  end

  def test_unreserved_characters_stay_literal_and_others_are_encoded
    client = s3

    assert_equal 'a-b_c.d~e', client.send(:uri_encode, 'a-b_c.d~e')
    assert_equal '%28x%29', client.send(:uri_encode, '(x)')
  end

  # The XML of a tax document: the browser shows it instead of offering a download.
  def test_put_sends_the_content_type_that_the_caller_names
    client = s3
    client.transport = transport = FakeTransport.new
    file = Tempfile.create(['cfdi', '.xml'])
    file.close

    client.put('cfdi/a.xml', file.path, content_type: 'application/xml')

    assert_equal 'application/xml', transport.headers['content-type']
    assert_includes transport.headers['authorization'], 'SignedHeaders=content-type;host;'
  ensure
    File.delete(file.path)
  end

  def test_put_signs_the_request_and_hands_it_to_the_transport
    client = s3(now: Time.utc(2026, 9, 5, 10, 0, 0))
    transport = FakeTransport.new
    client.transport = transport
    file = Tempfile.new(['statement', '.pdf'])
    file.binmode
    file.write("%PDF-1.4 fake\n")
    file.close

    client.put('accounts/AMEX/AMEX 2508.pdf', file.path)

    assert_equal 'https://my-bucket.s3.us-west-004.backblazeb2.com/accounts/AMEX/AMEX%202508.pdf',
                 transport.uri.to_s
    assert_equal Digest::SHA256.hexdigest(File.binread(file.path)),
                 transport.headers['x-amz-content-sha256']
    assert_equal 'application/pdf', transport.headers['content-type']
    assert_equal '20260905T100000Z', transport.headers['x-amz-date']
    prefix = 'AWS4-HMAC-SHA256 Credential=KEYID/20260905/us-west-004/s3/aws4_request, ' \
             'SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, Signature='
    assert transport.headers['authorization'].start_with?(prefix),
           "unexpected authorization: #{transport.headers['authorization']}"
    assert_match(/\A[0-9a-f]{64}\z/, transport.headers['authorization'].split('Signature=').last)
  ensure
    file&.unlink
  end

  def test_from_env_names_the_missing_variables
    with_env('S3_ENDPOINT' => nil, 'S3_BUCKET' => 'b', 'S3_KEY_ID' => nil, 'S3_KEY' => nil) do
      error = assert_raises(Dineritos::S3::Error) { Dineritos::S3.from_env }
      assert_equal 'S3 no está configurado: faltan S3_ENDPOINT, S3_KEY_ID, S3_KEY', error.message
    end
  end

  def test_region_is_derived_from_the_endpoint
    assert_includes s3.presigned_url('x.pdf'), '%2Fus-west-004%2Fs3%2F'
  end

  def test_explicit_region_overrides_the_endpoint
    client = Dineritos::S3.new(endpoint: 's3.us-west-004.backblazeb2.com', bucket: 'my-bucket',
                               key_id: 'KEYID', key: 'SECRET', region: 'eu-central-003')

    assert_includes client.presigned_url('x.pdf'), '%2Feu-central-003%2Fs3%2F'
  end

  def test_presigned_url_expires_in_ten_minutes_by_default
    assert_includes s3.presigned_url('x.pdf'), 'X-Amz-Expires=600&'
  end

  # Vector: "GET Bucket (List Objects) Version 2".
  def test_list_bucket_signature_matches_aws_docs_vector
    client = aws_docs_client
    headers = { 'host' => 'examplebucket.s3.amazonaws.com',
                'x-amz-content-sha256' => EMPTY_SHA256,
                'x-amz-date' => '20130524T000000Z' }
    request = client.send(:canonical_request, 'GET', '/', 'max-keys=2&prefix=J', headers, EMPTY_SHA256)
    signature = client.send(:signature, client.send(:string_to_sign, '20130524T000000Z', request),
                            '20130524')

    assert_equal '34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7', signature,
                 "computed canonical request:\n#{request}"
  end

  def test_list_sends_a_signed_get_with_the_prefix_in_the_query
    client = s3
    transport = FakeTransport.new
    transport.get_response = '<ListBucketResult></ListBucketResult>'
    client.transport = transport

    client.list('frijolero/accounts/AMEX/')

    assert_equal 'https://my-bucket.s3.us-west-004.backblazeb2.com/' \
                 '?list-type=2&prefix=frijolero%2Faccounts%2FAMEX%2F', transport.uri.to_s
    assert_equal EMPTY_SHA256, transport.headers['x-amz-content-sha256']
    assert_equal '20260905T143005Z', transport.headers['x-amz-date']
    assert_includes transport.headers['authorization'],
                    'SignedHeaders=host;x-amz-content-sha256;x-amz-date'
  end

  def test_get_gives_the_bytes_of_the_object_with_a_signed_request
    client = s3
    client.transport = transport = FakeTransport.new
    transport.get_response = '<xml/>'

    assert_equal '<xml/>', client.get('frijolero/cfdi/a b.xml')
    assert_equal 'https://my-bucket.s3.us-west-004.backblazeb2.com/frijolero/cfdi/a%20b.xml', transport.uri.to_s
    assert_includes transport.headers['authorization'], 'SignedHeaders=host;x-amz-content-sha256;x-amz-date'
  end

  def test_list_parses_keys_sizes_and_last_modified_from_the_xml
    body = <<~XML
      <ListBucketResult>
        <Contents>
          <Key>frijolero/accounts/AMEX/AMEX 2508.pdf</Key>
          <Size>12345</Size>
          <LastModified>2026-09-05T14:30:05.000Z</LastModified>
        </Contents>
        <Contents>
          <Key>frijolero/accounts/AT&amp;T/AT&amp;T 2508.pdf</Key>
          <Size>999</Size>
          <LastModified>2026-08-01T00:00:00.000Z</LastModified>
        </Contents>
      </ListBucketResult>
    XML
    transport = FakeTransport.new
    transport.get_response = body
    client = s3
    client.transport = transport

    entries = client.list('frijolero/accounts/')

    assert_equal 2, entries.size
    assert_equal 'frijolero/accounts/AMEX/AMEX 2508.pdf', entries[0][:key]
    assert_equal 12_345, entries[0][:size]
    assert_equal Time.iso8601('2026-09-05T14:30:05.000Z'), entries[0][:last_modified]
    assert_equal 'frijolero/accounts/AT&T/AT&T 2508.pdf', entries[1][:key]
    assert_equal 999, entries[1][:size]
  end

  def list_page(*keys)
    contents = keys.map { "<Contents><Key>#{it}</Key><LastModified>2026-09-05T14:30:05Z</LastModified></Contents>" }
    "<ListBucketResult>#{contents.join}</ListBucketResult>"
  end

  # list reads one page of 1000 keys, so delete_prefix lists again until nothing is left. Each
  # page goes in one request.
  def test_delete_prefix_deletes_a_page_at_a_time_until_the_list_is_empty
    client = s3
    client.transport = transport = FakeTransport.new
    transport.get_response = [list_page('l/a/A 2608.pdf', 'l/a/AT&amp;T 2609.pdf'), list_page('l/b/B 2608.pdf'),
                              list_page]

    client.delete_prefix('l/')

    assert_equal([['l/a/A 2608.pdf', 'l/a/AT&amp;T 2609.pdf'], ['l/b/B 2608.pdf']],
                 transport.posts.map { |_, body, _| body.scan(%r{<Key>(.*?)</Key>}).flatten })
    uri, body, headers = transport.posts.first
    assert_equal 'https://my-bucket.s3.us-west-004.backblazeb2.com/?delete=', uri
    assert_equal Digest::MD5.base64digest(body), headers['content-md5']
    assert_equal Digest::SHA256.hexdigest(body), headers['x-amz-content-sha256']
    assert_match(/\AAWS4-HMAC-SHA256 Credential=KEYID.*Signature=\h{64}\z/, headers['authorization'])
  end

  # The answer is a 200 also when a key failed. Without the error, the same page would come
  # back forever.
  def test_a_key_that_fails_raises
    client = s3
    client.transport = transport = FakeTransport.new
    transport.get_response = list_page('l/a.pdf')
    transport.post_response = '<DeleteResult><Error><Key>l/a.pdf</Key><Code>AccessDenied</Code></Error></DeleteResult>'

    error = assert_raises(Dineritos::S3::Error) { client.delete_prefix('l/') }

    assert_includes error.message, 'AccessDenied'
    assert_equal 1, transport.posts.size
  end

  def test_a_page_that_comes_back_whole_raises
    client = s3
    client.transport = transport = FakeTransport.new
    transport.get_response = [list_page('l/a.pdf'), list_page('l/a.pdf')]

    assert_raises(Dineritos::S3::Error) { client.delete_prefix('l/') }

    assert_equal 1, transport.posts.size
  end

  def test_transport_get_returns_the_body_on_success
    response = make_response(Net::HTTPOK, '200', '<ListBucketResult></ListBucketResult>')

    result = Net::HTTP.stub(:new, FakeHttp.new(response)) do
      Dineritos::S3::Transport.new.get(URI('https://example.com/b?list-type=2'), {})
    end

    assert_equal '<ListBucketResult></ListBucketResult>', result
  end

  def test_transport_get_raises_error_with_status_on_failure
    response = make_response(Net::HTTPForbidden, '403', '<Error>AccessDenied</Error>')

    error = Net::HTTP.stub(:new, FakeHttp.new(response)) do
      assert_raises(Dineritos::S3::Error) do
        Dineritos::S3::Transport.new.get(URI('https://example.com/b?list-type=2'), {})
      end
    end

    assert_equal 403, error.status
    assert_includes error.message, 'AccessDenied'
    assert_includes error.message, 'S3 GET'
  end

  def test_transport_raises_error_with_status_on_failure
    response = make_response(Net::HTTPForbidden, '403', '<Error>SignatureDoesNotMatch</Error>')

    error = Net::HTTP.stub(:new, FakeHttp.new(response)) do
      assert_raises(Dineritos::S3::Error) do
        Dineritos::S3::Transport.new.put(URI('https://example.com/b/k.pdf'), 'body', {})
      end
    end

    assert_equal 403, error.status
    assert_includes error.message, 'SignatureDoesNotMatch'
  end

  def test_transport_returns_the_response_on_success
    response = make_response(Net::HTTPOK, '200', '')

    result = Net::HTTP.stub(:new, FakeHttp.new(response)) do
      Dineritos::S3::Transport.new.put(URI('https://example.com/b/k.pdf'), 'body', {})
    end

    assert_same response, result
  end

  def test_from_env_strips_whitespace_from_credentials
    env = { 'S3_ENDPOINT' => 's3.us-west-000.backblazeb2.com', 'S3_BUCKET' => 'b',
            'S3_KEY_ID' => ' 000abc ', 'S3_KEY' => "K000 abc\n" }

    s3 = with_env(env) { Dineritos::S3.from_env }

    assert_equal '000abc', s3.instance_variable_get(:@key_id)
    assert_equal 'K000abc', s3.instance_variable_get(:@key)
  end

  # R2, Hetzner, DigitalOcean and MinIO do not name the region in the host.
  def test_from_env_takes_the_region_and_the_url_style
    env = { 'S3_ENDPOINT' => 'account.r2.cloudflarestorage.com', 'S3_BUCKET' => 'b',
            'S3_KEY_ID' => 'k', 'S3_KEY' => 's', 'S3_REGION' => 'auto', 'S3_PATH_STYLE' => '1' }

    url = with_env(env) { Dineritos::S3.from_env }.presigned_url('x.pdf')

    assert_includes url, 'https://account.r2.cloudflarestorage.com/b/x.pdf?'
    assert_includes url, '%2Fauto%2Fs3%2F'
  end

  private

  def make_response(klass, code, body)
    response = klass.new('1.1', code, '')
    response.instance_variable_set(:@body, body)
    def response.body
      @body
    end
    response
  end
end
