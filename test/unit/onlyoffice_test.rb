# frozen_string_literal: true

# Redmine plugin for Document Management System "Features"
#
# Marco Tenti <tentimarco0@gmail.com>, Karel Pičman <karel.picman@kontron.com>
#
# This file is part of Redmine DMSF plugin.
#
# Redmine DMSF plugin is free software: you can redistribute it and/or modify it under the terms of the GNU General
# Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any
# later version.
#
# Redmine DMSF plugin is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even
# the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for
# more details.
#
# You should have received a copy of the GNU General Public License along with Redmine DMSF plugin. If not, see
# <https://www.gnu.org/licenses/>.

require File.expand_path('../test_helper', __dir__)

# Unit tests for the DMSF ONLYOFFICE integration helpers.
class OnlyOfficeTest < ActiveSupport::TestCase
  test 'maps office extensions to ONLYOFFICE document types' do
    assert_equal 'word', RedmineDmsf::OnlyOffice.document_type('example.docx')
    assert_equal 'cell', RedmineDmsf::OnlyOffice.document_type('example.xlsx')
    assert_equal 'slide', RedmineDmsf::OnlyOffice.document_type('example.pptx')
    assert_equal 'pdf', RedmineDmsf::OnlyOffice.document_type('example.pdf')
  end

  test 'encodes and verifies HS256 JWT tokens' do
    token = RedmineDmsf::OnlyOffice.jwt_encode({ value: 'test', exp: 5.minutes.from_now.to_i }, 'secret')
    payload = RedmineDmsf::OnlyOffice.jwt_decode(token, 'secret')

    assert_equal 'test', payload['value']
  end

  test 'rejects JWT tokens signed with another secret' do
    token = RedmineDmsf::OnlyOffice.jwt_encode({ value: 'test' }, 'secret')

    assert_raises RedmineDmsf::OnlyOffice::InvalidToken do
      RedmineDmsf::OnlyOffice.jwt_decode(token, 'another-secret')
    end
  end

  test 'supports the HMAC algorithms exposed by ONLYOFFICE settings' do
    %w[HS256 HS384 HS512].each do |algorithm|
      token = RedmineDmsf::OnlyOffice.jwt_encode({ value: algorithm }, 'secret', algorithm: algorithm)
      payload = RedmineDmsf::OnlyOffice.jwt_decode(token, 'secret', algorithm: algorithm)

      assert_equal algorithm, payload['value']
    end
  end

  test 'rejects non-object JWT headers and payloads' do
    [[], nil, 'invalid'].each do |value|
      token = RedmineDmsf::OnlyOffice.jwt_encode(value, 'secret')
      assert_raises(RedmineDmsf::OnlyOffice::InvalidToken) do
        RedmineDmsf::OnlyOffice.jwt_decode(token, 'secret')
      end
      segments = token.split('.')
      segments[0] = Base64.urlsafe_encode64(value.to_json, padding: false)
      assert_raises(RedmineDmsf::OnlyOffice::InvalidToken) do
        RedmineDmsf::OnlyOffice.jwt_decode(segments.join('.'), 'secret')
      end
    end
  end

  test 'document keys are stable within an installation and distinct across installations' do
    file = Struct.new(:id).new(5)
    revision = Struct.new(:id, :checksum).new(7, 'MD5:identical-content')
    RedmineDmsf::OnlyOffice.stubs(:storage_secret).returns('installation-one')
    first = RedmineDmsf::OnlyOffice.document_key(file, revision)
    assert_equal first, RedmineDmsf::OnlyOffice.document_key(file, revision)
    RedmineDmsf::OnlyOffice.stubs(:storage_secret).returns('installation-two')
    assert_not_equal first, RedmineDmsf::OnlyOffice.document_key(file, revision)
    assert_operator first.length, :<=, 128
  end

  test 'uses the supplied session key in the editor configuration' do
    revision = Struct.new(:name).new('example.docx')
    user = Struct.new(:id, :name, :language).new(7, 'Editor', 'en')

    RedmineDmsf.stubs(:onlyoffice_jwt_secret).returns('')

    config = RedmineDmsf::OnlyOffice.editor_config(
      revision: revision,
      user: user,
      mode: 'view',
      key: 'separate-view-key',
      download_url: 'https://redmine.test/download',
      callback_url: 'https://redmine.test/callback',
      back_url: 'https://redmine.test/dmsf/file/1'
    )

    assert_equal 'separate-view-key', config[:document][:key]
    assert_equal false, config[:document][:permissions][:edit]
  end

  test 'decodes a signed callback token from the request body' do
    payload = { 'key' => 'document-key', 'status' => 2 }
    token = RedmineDmsf::OnlyOffice.jwt_encode(payload, 'secret')
    request = Struct.new(:raw_post, :headers).new({ token: token }.to_json, {})

    RedmineDmsf.stubs(:onlyoffice_jwt_secret).returns('secret')
    RedmineDmsf.stubs(:onlyoffice_jwt_algorithm).returns('HS256')
    RedmineDmsf.stubs(:onlyoffice_jwt_header).returns('Authorization')

    assert_equal payload, RedmineDmsf::OnlyOffice.callback_payload(request)
  end

  test 'decodes a signed callback payload from the authorization header' do
    payload = { 'key' => 'document-key', 'status' => 4 }
    token = RedmineDmsf::OnlyOffice.jwt_encode({ payload: payload }, 'secret')
    body = payload.merge('status' => 2, 'url' => 'https://untrusted.example/file.docx')
    request = Struct.new(:raw_post, :headers).new(body.to_json, { 'Authorization' => "Bearer #{token}" })

    RedmineDmsf.stubs(:onlyoffice_jwt_secret).returns('secret')
    RedmineDmsf.stubs(:onlyoffice_jwt_algorithm).returns('HS256')
    RedmineDmsf.stubs(:onlyoffice_jwt_header).returns('Authorization')

    assert_equal payload, RedmineDmsf::OnlyOffice.callback_payload(request)
  end

  test 'rejects malformed callback bodies and unsigned tokens for another operation' do
    ['', 'secret'].each do |secret|
      RedmineDmsf.stubs(:onlyoffice_jwt_secret).returns(secret)
      empty_arr = []
      [empty_arr, nil, 'invalid'].each do |body|
        request = Struct.new(:raw_post, :headers).new(body.to_json, {})
        assert_raises(RedmineDmsf::OnlyOffice::InvalidToken) { RedmineDmsf::OnlyOffice.callback_payload(request) }
      end
    end
    RedmineDmsf.stubs(:onlyoffice_jwt_secret).returns('')
    request = Struct.new(:raw_post, :headers).new({ operation: 'command' }.to_json, {})
    assert_raises(RedmineDmsf::OnlyOffice::InvalidToken) { RedmineDmsf::OnlyOffice.callback_payload(request) }
  end

  test 'rejects callback JWTs for another operation and malformed header payloads' do
    RedmineDmsf.stubs(:onlyoffice_jwt_secret).returns('secret')
    RedmineDmsf.stubs(:onlyoffice_jwt_algorithm).returns('HS256')
    RedmineDmsf.stubs(:onlyoffice_jwt_header).returns('Authorization')
    payload = { key: 'document-key', status: 2, operation: 'command' }
    token = RedmineDmsf::OnlyOffice.jwt_encode(payload, 'secret')
    request = Struct.new(:raw_post, :headers).new({ token: token }.to_json, {})
    assert_raises(RedmineDmsf::OnlyOffice::InvalidToken) { RedmineDmsf::OnlyOffice.callback_payload(request) }

    [{ operation: 'command', payload: {} }, { payload: payload }, { payload: [] }].each do |claims|
      token = RedmineDmsf::OnlyOffice.jwt_encode(claims, 'secret')
      request = Struct.new(:raw_post, :headers).new('{}', { 'Authorization' => "Bearer #{token}" })
      assert_raises(RedmineDmsf::OnlyOffice::InvalidToken) { RedmineDmsf::OnlyOffice.callback_payload(request) }
    end
  end

  test 'rejects download URLs outside the configured Document Server origins' do
    RedmineDmsf.stubs(:onlyoffice_document_server_url).returns('https://office.example.test')
    RedmineDmsf.stubs(:onlyoffice_document_server_internal_url).returns('')
    Net::HTTP.expects(:new).never
    ['http://unrelated.example/file', 'http://office.example.test/file',
     'https://office.example.test:8443/file'].each do |url|
      assert_raises(RedmineDmsf::OnlyOffice::InvalidDownloadUrl) do
        RedmineDmsf::OnlyOffice.download_to_tempfile(url)
      end
    end
  end

  test 'rewrites reverse proxy base paths without duplicating them' do
    rewritten = RedmineDmsf::OnlyOffice.replace_base(
      'https://office.example.test/onlyoffice/cache/file.docx?token=1',
      'https://office.example.test/onlyoffice',
      'http://documentserver'
    )

    assert_equal 'http://documentserver/cache/file.docx?token=1', rewritten
  end
end
