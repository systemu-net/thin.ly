# Creator-page features ship per creator first (CREATOR_PAGES.md §7):
#
#   bin/rails "thinly:creator_pages:enable[sdemian]"          posts for @sdemian
#   bin/rails "thinly:creator_pages:disable[sdemian]"
#   bin/rails thinly:creator_pages:list
#
# CREATOR_FEATURES=posts switches a feature on for everyone instead.
namespace :thinly do
  namespace :creator_pages do
    desc "Switch a creator-page feature on for one creator (default: posts)"
    task :enable, %i[handle feature] => :environment do |_task, args|
      profile = Profile.find_by_handle(args[:handle].to_s) or abort("No page @#{args[:handle]}")
      feature = args[:feature].presence || "posts"
      profile.enable_feature!(feature)
      puts "#{feature} is on for @#{profile.handle}."
    end

    desc "Switch a creator-page feature off for one creator (default: posts)"
    task :disable, %i[handle feature] => :environment do |_task, args|
      profile = Profile.find_by_handle(args[:handle].to_s) or abort("No page @#{args[:handle]}")
      feature = args[:feature].presence || "posts"
      profile.disable_feature!(feature)
      puts "#{feature} is off for @#{profile.handle}."
    end

    desc "List the creators each creator-page feature is switched on for"
    task list: :environment do
      Profile::FEATURES.each do |feature|
        everyone = Profile.features_for_everyone.include?(feature)
        handles = Profile.where("features @> ?", [ feature ].to_json).order(:handle).pluck(:handle)
        puts "#{feature}: #{everyone ? 'everyone (CREATOR_FEATURES)' : handles.map { |h| "@#{h}" }.join(', ').presence || 'nobody yet'}"
      end
    end
  end
end
