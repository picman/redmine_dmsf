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

# Handles ONLYOFFICE editor, download, and callback requests for DMSF files.
class DmsfOnlyofficeController < ApplicationController
  menu_item :dmsf

  before_action :require_onlyoffice
  before_action :find_file, only: %i[view edit]
  before_action :authorize, only: %i[view edit]
  before_action :check_dmsf_permissions, only: %i[view edit]
  # Document Server requests are authenticated by signed tokens, not browser sessions.
  skip_before_action :check_if_login_required, only: %i[download callback]
  skip_before_action :verify_authenticity_token, only: :callback

  def view
    render_editor('view')
  end

  def edit
    return render_403 if User.current.anonymous?
    return render_403 unless RedmineDmsf::OnlyOffice.editable?(@file.name)
    return render_403 if @file.locked_for_user?

    render_editor('edit')
  end

  def download
    previous_user = User.current
    claims = RedmineDmsf::OnlyOffice.decode_storage_token(params[:token], purpose: 'download')
    file = DmsfFile.visible.find(claims.fetch('file_id'))
    revision = DmsfFileRevision.visible.find(claims.fetch('revision_id'))
    user = token_user(claims)
    raise ActiveRecord::RecordNotFound unless revision.dmsf_file_id == file.id && revision.file.attached?

    User.current = user
    unless file_accessible?(file, user)
      raise RedmineDmsf::OnlyOffice::InvalidToken, 'The user is no longer allowed to download this DMSF file'
    end

    expires_in 0.years, 'must-revalidate' => true
    if ActiveStorage::Blob.service.is_a?(ActiveStorage::Service::DiskService)
      key = revision.file.blob.key
      path = File.join(ActiveStorage::Blob.service.root, key[0..1], key[2..3], key)
      send_file path, filename: revision.name, type: revision.content_type, disposition: 'attachment'
    else
      send_data revision.file.download, filename: revision.name, type: revision.content_type, disposition: 'attachment'
    end
  rescue RedmineDmsf::OnlyOffice::InvalidToken, ActiveRecord::RecordNotFound => e
    Rails.logger.warn "ONLYOFFICE DMSF download rejected: #{e.message}"
    render_404
  ensure
    User.current = previous_user
  end

  def callback
    body = RedmineDmsf::OnlyOffice.callback_payload(request)
    claims = RedmineDmsf::OnlyOffice.decode_storage_token(params[:token], purpose: 'callback')
    raise RedmineDmsf::OnlyOffice::InvalidToken, 'Document key mismatch' unless body['key'] == claims['key']

    status = body['status'].to_i
    case status
    when 2
      save_revision(body, claims)
    when 1, 4, 6
      # Status 6 is a force-save. We intentionally persist only the final status 2,
      # otherwise repeated force-saves with the same document key would create revision spam.
    when 3, 7
      Rails.logger.error "ONLYOFFICE reported save error status #{status} for #{body['key']}"
      return render json: { error: 1 }
    else
      raise RedmineDmsf::OnlyOffice::InvalidToken, 'Unsupported callback status'
    end

    render json: { error: 0 }
  rescue RedmineDmsf::OnlyOffice::Error, ActiveRecord::RecordNotFound => e
    Rails.logger.error "ONLYOFFICE DMSF callback failed: #{e.class}: #{e.message}"
    render json: { error: 1 }
  rescue StandardError => e
    backtrace = e.backtrace&.first(10)&.join("\n")
    Rails.logger.error "ONLYOFFICE DMSF callback failed: #{e.class}: #{e.message}\n#{backtrace}"
    render json: { error: 1 }
  end

  private

  def require_onlyoffice
    return if RedmineDmsf::OnlyOffice.enabled?

    render_404
  end

  def find_file
    @file = DmsfFile.visible.find(params[:id])
    @project = @file.project
    raise ActiveRecord::RecordNotFound unless @project.active? && @project.module_enabled?(:dmsf)
  rescue ActiveRecord::RecordNotFound
    render_404
  end

  def check_dmsf_permissions
    return if file_accessible?(@file, User.current)

    render_403
  end

  def file_accessible?(file, user, edit: false)
    return false unless (user.active? || user.anonymous?) && file.deleted == DmsfFile::STATUS_ACTIVE &&
                        file.project&.active? && file.project.module_enabled?(:dmsf) &&
                        user.allowed_to?(:view_dmsf_files, file.project)
    return false if edit && (user.anonymous? || !user.active? ||
                             !user.allowed_to?(:file_manipulation, file.project))

    folder = file.dmsf_folder
    while folder
      return false unless folder.deleted == DmsfFolder::STATUS_ACTIVE

      folder = folder.dmsf_folder
    end
    DmsfFolder.permissions?(file.dmsf_folder, allow_system: true, file: true)
  end

  def token_user(claims)
    return User.anonymous if claims['anonymous']

    User.find(claims.fetch('user_id'))
  end

  # The context menu passes the page the user came from as a local path. The
  # editor opens goback in a new tab, so an absolute URL would be an open
  # redirect and is ignored.
  def absolute_back_url(candidate)
    path = candidate.to_s
    return nil unless path.start_with?('/') && !path.start_with?('//') && !path.match?(/[\r\n]/)

    "#{Setting.protocol}://#{Setting.host_name}#{path}"
  end

  def render_editor(mode)
    @revision = @file.last_revision
    raise ActiveRecord::RecordNotFound unless @revision&.file&.attached?
    raise ActiveRecord::RecordNotFound unless RedmineDmsf::OnlyOffice.viewable?(@revision.name)

    key = RedmineDmsf::OnlyOffice.document_key(@file, @revision)
    # Keep view-only sessions separate from collaborative edit sessions. Otherwise a viewer
    # joining last could replace the callback URL selected by ONLYOFFICE for the edit session.
    key = "#{key}-view" if mode == 'view'
    download_token = RedmineDmsf::OnlyOffice.storage_token(
      file: @file, revision: @revision, user: User.current, purpose: 'download', key: key
    )
    callback_token = RedmineDmsf::OnlyOffice.storage_token(
      file: @file, revision: @revision, user: User.current, purpose: 'callback', key: key, mode: mode
    )

    public_download_url = dmsf_onlyoffice_download_url(
      @file,
      token: download_token,
      filename: @revision.name,
      protocol: Setting.protocol,
      host: Setting.host_name
    )
    public_callback_url = dmsf_onlyoffice_callback_url(
      token: callback_token,
      protocol: Setting.protocol,
      host: Setting.host_name
    )
    back_url = absolute_back_url(params[:back_url]) ||
               dmsf_file_url(
                 @file,
                 protocol: Setting.protocol,
                 host: Setting.host_name
               )

    @onlyoffice_api_url = RedmineDmsf::OnlyOffice.api_url
    @onlyoffice_config = RedmineDmsf::OnlyOffice.editor_config(
      revision: @revision,
      user: User.current,
      mode: mode,
      key: key,
      download_url: RedmineDmsf::OnlyOffice.internal_redmine_url(public_download_url),
      callback_url: RedmineDmsf::OnlyOffice.internal_redmine_url(public_callback_url),
      back_url: back_url
    )
    RedmineDmsf::OnlyOffice.warn_unreachable_endpoints
    @mode = mode
    response.headers['Cache-Control'] = 'no-store'
    render action: 'editor'
  end

  def save_revision(body, claims)
    previous_user = User.current
    raise RedmineDmsf::OnlyOffice::InvalidToken, 'The ONLYOFFICE session is view-only' unless claims['mode'] == 'edit'

    file = DmsfFile.visible.find(claims.fetch('file_id'))
    source = DmsfFileRevision.visible.find(claims.fetch('revision_id'))
    user = token_user(claims)
    raise ActiveRecord::RecordNotFound unless source.dmsf_file_id == file.id
    return if file.dmsf_file_revisions.exists?(onlyoffice_key: claims.fetch('key'))
    raise RedmineDmsf::OnlyOffice::Error, 'Missing callback file URL' if body['url'].blank?

    User.current = user
    unless file_accessible?(file, user, edit: true)
      raise RedmineDmsf::OnlyOffice::Error, 'The editing user is no longer allowed to update this DMSF file'
    end
    raise RedmineDmsf::OnlyOffice::Error, 'The DMSF file is locked by another user' if file.locked_for_user?

    max_bytes = Setting.attachment_max_size.to_i.kilobytes
    max_bytes = nil unless max_bytes.positive?
    tempfile = RedmineDmsf::OnlyOffice.download_to_tempfile(body['url'], max_bytes: max_bytes)
    filename = callback_filename(body, source)
    content_type = if filename == source.name
                     source.content_type
                   else
                     Redmine::MimeType.of(filename).presence || 'application/octet-stream'
                   end
    blob = ActiveStorage::Blob.create_after_unfurling!(
      io: tempfile, filename: filename, content_type: content_type, identify: false
    )
    blob.upload_without_unfurling(tempfile)
    revision_created = false

    DmsfFile.transaction do
      file = DmsfFile.visible.lock.find(file.id)
      next if file.dmsf_file_revisions.exists?(onlyoffice_key: claims.fetch('key'))

      user = token_user(claims).reload
      User.current = user
      unless file_accessible?(file, user, edit: true)
        raise RedmineDmsf::OnlyOffice::Error, 'The editing user is no longer allowed to update this DMSF file'
      end

      current_revision = file.dmsf_file_revisions.visible.first
      unless current_revision&.id == source.id
        raise RedmineDmsf::OnlyOffice::Error,
              'A newer DMSF revision was created while the ONLYOFFICE editor was open'
      end
      raise RedmineDmsf::OnlyOffice::Error, 'The DMSF file is locked by another user' if file.locked_for_user?
      source.reload
      unless source.visible? && source.file.attached? &&
             RedmineDmsf::OnlyOffice.document_key(file, source) == claims['key']
        raise RedmineDmsf::OnlyOffice::Error, 'The source document changed while the ONLYOFFICE editor was open'
      end

      revision = source.clone
      revision.dmsf_file = file
      revision.user = user
      revision.source_revision = source
      revision.name = filename
      revision.onlyoffice_key = claims.fetch('key')
      revision.comment = I18n.with_locale(user.language.presence || I18n.default_locale) do
        I18n.t(:comment_dmsf_onlyoffice_revision)
      end
      revision.reset_workflow
      version_component = RedmineDmsf.onlyoffice_version_constant
      if version_component == DmsfFileRevision::PATCH_VERSION && revision.minor_version.nil?
        revision.minor_version = 0
        revision.increase_version(version_component)
      elsif version_component == DmsfFileRevision::MINOR_VERSION && revision.minor_version.nil?
        revision.minor_version = 1
        revision.patch_version = nil
      else
        revision.increase_version(version_component)
      end
      revision.size = blob.byte_size
      revision.shared_file.attach(blob)

      custom_values = source.custom_field_values.to_h do |value|
        [value.custom_field_id.to_s, value.value]
      end
      revision.copy_custom_field_values(ActionController::Parameters.new(custom_values), source)
      revision.save!

      file.last_revision = revision
      file.save!
      revision_created = true
    end

    return unless revision_created

    Rails.logger.info "Created DMSF revision #{file.last_revision.id} from ONLYOFFICE document #{claims['key']}"
    call_hook :dmsf_helper_upload_after_commit, { file: file }

    begin
      DmsfMailer.deliver_files_updated(file.project, [file])
    rescue StandardError => e
      Rails.logger.error "Could not send ONLYOFFICE update notifications: #{e.message}"
    end
  rescue ActiveRecord::RecordNotUnique
    raise unless DmsfFileRevision.exists?(dmsf_file_id: claims['file_id'], onlyoffice_key: claims['key'])

    Rails.logger.info "Ignoring duplicate ONLYOFFICE callback for #{claims['key']}"
  ensure
    User.current = previous_user
    tempfile&.close!
    purge_unattached_blob(blob)
  end

  def callback_filename(body, source)
    extension = body['filetype'].presence || RedmineDmsf::OnlyOffice.extension(source.name)
    unless extension.is_a?(String) && extension.match?(/\A[a-zA-Z0-9]{1,16}\z/) &&
           RedmineDmsf::OnlyOffice.viewable?("document.#{extension}") &&
           RedmineDmsf::OnlyOffice.document_type("document.#{extension}") ==
             RedmineDmsf::OnlyOffice.document_type(source.name)
      raise RedmineDmsf::OnlyOffice::Error, 'Unsupported callback document format'
    end

    extension = extension.downcase
    return source.name if extension == RedmineDmsf::OnlyOffice.extension(source.name)

    stem = File.basename(source.name, File.extname(source.name)).each_char.take(254 - extension.length).join
    "#{stem}.#{extension}"
  end

  def purge_unattached_blob(blob)
    blob.purge if blob && !blob.attachments.exists?
  rescue StandardError => e
    Rails.logger.error "Could not clean up ONLYOFFICE upload: #{e.class}: #{e.message}"
  end
end
