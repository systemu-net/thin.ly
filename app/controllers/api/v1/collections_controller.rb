module Api
  module V1
    # A creator's highlights (CREATOR_PAGES.md §1): named sets of posts shown as
    # round covers above the grid.
    #
    #   GET    /api/v1/collections
    #   POST   /api/v1/collections          { title, post_ids, cover_photo_id }
    #   PATCH  /api/v1/collections/:id      the same fields
    #   DELETE /api/v1/collections/:id
    #   POST   /api/v1/collections/reorder  { ids }
    class CollectionsController < ApplicationController
      include PostsSwitchedOn

      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!
      before_action :require_posts
      before_action :set_collection, only: %i[update destroy]

      def index
        render json: { collections: @profile.collections.includes(:collection_posts, :cover_media_asset).map { |c| present(c) } }
      end

      def create
        collection = @profile.collections.new(position: (@profile.collections.maximum(:position) || -1) + 1)
        save(collection, status: :created)
      end

      def update
        save(@collection)
      end

      def destroy
        @collection.destroy!
        head :no_content
      end

      def reorder
        ids = Array(params[:ids]).map(&:to_i)
        own = @profile.collections.where(id: ids).pluck(:id).to_set
        Collection.transaction do
          ids.select { |id| own.include?(id) }.each_with_index do |id, index|
            Collection.where(id: id).update_all(position: index, updated_at: Time.current)
          end
        end
        index
      end

      private

      def set_collection
        @collection = @profile.collections.find_by(id: params[:id])
        render json: { error: "Highlight not found" }, status: :not_found unless @collection
      end

      def save(collection, status: :ok)
        Collection.transaction do
          collection.title = params[:title].to_s.squish if params.key?(:title)
          if params.key?(:cover_photo_id)
            cover = params[:cover_photo_id].presence && current_user.media_assets.find_by(id: params[:cover_photo_id])
            collection.cover_media_asset = cover || nil
          end
          collection.save!
          collection.assign_posts!(params[:post_ids]) if params.key?(:post_ids)
        end
        render json: { collection: present(collection.reload) }, status: status
      rescue ActiveRecord::RecordInvalid => e
        render json: { error: e.record.errors.full_messages.first, errors: e.record.errors.full_messages }, status: :unprocessable_content
      end

      def present(collection)
        cover = collection.cover
        {
          id: collection.id,
          title: collection.title,
          position: collection.position,
          post_ids: collection.collection_posts.map(&:post_id),
          cover_photo_id: collection.cover_media_asset_id,
          cover: cover && { src: cover.url("grid"), placeholder: cover.placeholder, color: cover.dominant_color }
        }
      end
    end
  end
end
