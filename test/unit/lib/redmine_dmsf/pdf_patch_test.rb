# frozen_string_literal: true

# Redmine plugin for Document Management System "Features"
#
# Karel Pičman <karel.picman@kontron.com>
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

require File.expand_path('../../../../test_helper', __FILE__)

# PDF patch tests
class PdfPatchTest < RedmineDmsf::Test::UnitTest
  def setup
    super
    # Set up test data
    @gif_file = DmsfFile.find(7) # Has revision 6 with blob 6 (test.gif, image/gif)
    @pdf_file = DmsfFile.find(8) # Has revision 7 with blob 7 (test.pdf, application/pdf)
    @txt_file = DmsfFile.find(1) # Has revision 1 with blob 1 (test.txt, text/plain)
  end

  def test_get_image_filename_with_gif
    User.current = @jsmith
    # Create a mock PDF exporter instance
    pdf_exporter = Redmine::Export::PDF::ITCPDF.new('en')

    # Test with a GIF file (should return path)
    attrname = "/dmsf/files/#{@gif_file.id}/"
    result = pdf_exporter.send(:get_image_filename, attrname)

    assert_not_nil result
    # Result should be a path that includes the filename
    assert result.include?("#{@gif_file.id}")
    # Result should be a valid file path
    assert File.exist?(result)
  end

  def test_get_image_filename_with_pdf
    User.current = @jsmith
    pdf_exporter = Redmine::Export::PDF::ITCPDF.new('en')

    # Test with a PDF file (should return nil - not an embeddable image)
    attrname = "/dmsf/files/#{@pdf_file.id}/"
    result = pdf_exporter.send(:get_image_filename, attrname)

    assert_nil result
  end

  def test_get_image_filename_with_txt
    User.current = @jsmith
    pdf_exporter = Redmine::Export::PDF::ITCPDF.new('en')

    # Test with a TXT file (should return nil - not an image)
    attrname = "/dmsf/files/#{@txt_file.id}/"
    result = pdf_exporter.send(:get_image_filename, attrname)

    assert_nil result
  end

  def test_get_image_filename_with_nonexistent_file
    User.current = @jsmith
    pdf_exporter = Redmine::Export::PDF::ITCPDF.new('en')

    # Test with a non-existent file ID
    attrname = '/dmsf/files/99999/'
    result = pdf_exporter.send(:get_image_filename, attrname)

    assert_nil result
  end

  def test_get_image_filename_with_non_dmsf_path
    User.current = @jsmith
    pdf_exporter = Redmine::Export::PDF::ITCPDF.new('en')
    # Set up @attachments to avoid NoMethodError when calling super
    pdf_exporter.instance_variable_set(:@attachments, [])

    # Test with a non-DMSF path (should call super)
    # This tests that the patch doesn't break regular attachment handling
    attrname = '/attachments/download/1/test.txt'
    # We can't easily test the super call without mocking, but we can verify
    # it doesn't raise an error
    assert_nothing_raised do
      pdf_exporter.send(:get_image_filename, attrname)
    end
  end

  def test_get_image_filename_without_user
    # Test with no current user (should return nil for visibility check)
    User.current = nil
    pdf_exporter = Redmine::Export::PDF::ITCPDF.new('en')

    attrname = "/dmsf/files/#{@gif_file.id}/"
    result = pdf_exporter.send(:get_image_filename, attrname)

    # Without a user, visible? should return false
    assert_nil result
  end

  def test_get_image_filename_with_unauthorized_user
    # Create a user without permissions
    unauthorized_user = User.new(login: 'unauthorized', firstname: 'Unauthorized', lastname: 'User')
    unauthorized_user.save(validate: false)

    User.current = unauthorized_user
    pdf_exporter = Redmine::Export::PDF::ITCPDF.new('en')

    attrname = "/dmsf/files/#{@gif_file.id}/"
    result = pdf_exporter.send(:get_image_filename, attrname)

    # User without view_dmsf_files permission should not see the file
    assert_nil result
  end

  def test_embedable_image_types_constant
    # Test that the constant is defined and contains the expected types
    Redmine::Export::PDF::ITCPDF.new('en')

    assert defined?(RedmineDmsf::Patches::PdfPatch::EMBEDDABLE_IMAGE_TYPES)
    assert RedmineDmsf::Patches::PdfPatch::EMBEDDABLE_IMAGE_TYPES.include?('image/gif')
    assert RedmineDmsf::Patches::PdfPatch::EMBEDDABLE_IMAGE_TYPES.include?('image/jpeg')
    assert RedmineDmsf::Patches::PdfPatch::EMBEDDABLE_IMAGE_TYPES.include?('image/png')
    assert RedmineDmsf::Patches::PdfPatch::EMBEDDABLE_IMAGE_TYPES.include?('image/webp')
    assert_equal 4, RedmineDmsf::Patches::PdfPatch::EMBEDDABLE_IMAGE_TYPES.size
  end

  def test_get_image_filename_with_deleted_file
    User.current = @jsmith
    pdf_exporter = Redmine::Export::PDF::ITCPDF.new('en')

    # File 3 is deleted (deleted: 1 in fixtures)
    deleted_file = DmsfFile.find(3)
    attrname = "/dmsf/files/#{deleted_file.id}/"
    result = pdf_exporter.send(:get_image_filename, attrname)

    # Deleted files should not be returned
    assert_nil result
  end

  def test_get_image_filename_with_file_without_attachment
    User.current = @jsmith
    pdf_exporter = Redmine::Export::PDF::ITCPDF.new('en')

    # File 8 has blob 8 which is marked as "File is not physically present"
    # So the file is not attached
    file_without_attachment = DmsfFile.find(8)
    # Detach the file if it's attached
    file_without_attachment.last_revision.file.purge if file_without_attachment.last_revision&.file&.attached?

    attrname = "/dmsf/files/#{file_without_attachment.id}/"
    result = pdf_exporter.send(:get_image_filename, attrname)

    # Files without attachments should return nil
    assert_nil result
  end
end
