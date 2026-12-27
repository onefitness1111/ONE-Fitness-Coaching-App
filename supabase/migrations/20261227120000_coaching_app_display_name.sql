-- One business name for the owner everywhere: "ONE Fitness | Coaching App".
-- Coach Chris picked it on Dec 27, 2026. The app copy is kMarketplaceName
-- (lib/core/utils/chat_channels.dart) and the Edge Function copy is
-- supabase/functions/_shared/businessName.mjs. Change all three together.
-- Historical migrations keep the previous Marketplace name.
-- Not applied to the live database by this change.

create or replace function public.business_display_name()
returns text
language sql
immutable
set search_path to 'public'
as $$
  select 'ONE Fitness | Coaching App'::text;
$$;

grant execute on function public.business_display_name() to authenticated, service_role;

-- Stored platform settings still carrying the previous display name.
update public.platform_settings
set data = jsonb_set(
  data,
  '{workouts,businessName}',
  '"ONE Fitness | Coaching App"'::jsonb,
  true
)
where id = 'global'
  and lower(coalesce(data -> 'workouts' ->> 'businessName', '')) in (
    'one fitness marketplace',
    'the one fitness marketplace',
    'the one fitness | coaching app'
  );

-- Automation email copy that still names the previous brand.
update public.email_templates
set
  subject = replace(replace(replace(subject,
    'The ONE Fitness Marketplace', 'ONE Fitness | Coaching App'),
    'ONE Fitness Marketplace', 'ONE Fitness | Coaching App'),
    'One Fitness Marketplace', 'ONE Fitness | Coaching App'),
  body = replace(replace(replace(body,
    'The ONE Fitness Marketplace', 'ONE Fitness | Coaching App'),
    'ONE Fitness Marketplace', 'ONE Fitness | Coaching App'),
    'One Fitness Marketplace', 'ONE Fitness | Coaching App')
where subject ilike '%fitness marketplace%'
   or body ilike '%fitness marketplace%';
