-- readiness_notifications_staging.sql: uji migrasi 0026 (M4.4a) untuk Supabase SQL Editor. Data sintetis.
-- Diakhiri exception: semua perubahan dibatalkan.

do $test$
declare
  org_a uuid; site_t uuid; team_t uuid; today date;
  u_spvtim uuid; u_hseo uuid; u_wrk uuid; u_mgr uuid;
  w_t uuid; w_self uuid; pos uuid; cmp uuid; prof uuid; wc uuid;
  e record; n bigint; checks int := 0;
begin
  select id into org_a from organization order by name limit 1;
  select id into u_spvtim from user_profile where organization_id = org_a and email like 'spvtim1@%';
  select id into u_mgr from user_profile where organization_id = org_a and email like 'hsemgr@%';
  select id into u_wrk from user_profile where organization_id = org_a and email like 'pekerja1@%';
  select id into w_self from worker where user_id = u_wrk;
  select ura.scope_id, t.site_id into team_t, site_t from user_role_assignment ura join team t on t.id = ura.scope_id
   where ura.user_id = u_spvtim and ura.scope_type = 'TEAM' and ura.revoked_at is null limit 1;
  today := app.site_today(site_t);
  select ura.user_id into u_hseo from user_role_assignment ura
   where ura.organization_id = org_a and ura.role_code = 'HSE_OFFICER' and ura.scope_type = 'SITE' and ura.scope_id = site_t
     and ura.revoked_at is null limit 1;
  select tm.worker_id into w_t from team_member tm join worker wk on wk.id = tm.worker_id
   where tm.team_id = team_t and wk.worker_status = 'ACTIVE' and wk.user_id is null
     and tm.valid_from <= today and (tm.valid_until is null or tm.valid_until >= today)
   order by tm.worker_id limit 1;
  if w_t is null or u_hseo is null or w_self is null then raise exception 'PRASYARAT GAGAL'; end if;

  insert into job_position (organization_id, name, code) values (org_a, 'Uji Notifikasi', 'UJI-NTF') returning id into pos;
  insert into competency (organization_id, name, code) values (org_a, 'Uji NTF Kompetensi', 'UJI-NTF-CMP') returning id into cmp;
  update worker set job_position_id = pos where id in (w_t, w_self);
  -- evaluasi pertama (tanpa status sebelumnya) tidak mengirim notifikasi
  perform app.readiness_evaluate(w_t, 'MANUAL', null);
  perform app.readiness_evaluate(w_self, 'MANUAL', null);
  delete from readiness_current where worker_id = w_t;
  perform app.readiness_evaluate(w_t, 'MANUAL', null);
  if exists (select 1 from notification_event where notification_type like 'READINESS_%' and entity_id in (w_t, w_self)) then
    raise exception 'N1 GAGAL: evaluasi pertama mengirim notifikasi';
  end if;
  checks := checks + 1;

  insert into requirement_profile (organization_id, job_position_id, profile_version) values (org_a, pos, 1) returning id into prof;
  insert into requirement_profile_item (organization_id, profile_id, item_type, competency_id) values (org_a, prof, 'COMPETENCY', cmp);
  update requirement_profile set status = 'ACTIVE' where id = prof;

  -- N2 status sama (tetap NOT_READY, alasan berubah) tidak mengirim notifikasi
  perform app.readiness_evaluate(w_t, 'EVENT', null);
  if exists (select 1 from notification_event where notification_type like 'READINESS_%' and entity_id = w_t) then
    raise exception 'N2 GAGAL: status tetap tetapi notifikasi terkirim';
  end if;
  checks := checks + 1;

  -- N3 NOT_READY -> READY: READINESS_READY ke Supervisor tim, tidak ke HSE Officer
  insert into worker_competency (organization_id, site_id, worker_id, competency_id, valid_from, valid_until, created_by,
                                 verification_status, verified_by, verified_at)
  values (org_a, site_t, w_t, cmp, today - 10, today + 200, u_hseo, 'VERIFIED', u_mgr, now()) returning id into wc;
  perform app.readiness_evaluate(w_t, 'EVENT', null);
  select * into e from notification_event where notification_type = 'READINESS_READY' and entity_id = w_t;
  if e.id is null or e.variant <> 'STAFF' or not (u_spvtim = any (e.recipient_user_ids)) or u_hseo = any (e.recipient_user_ids) then
    raise exception 'N3 GAGAL: READINESS_READY %', row_to_json(e);
  end if;
  if (select count(*) from notification_event where entity_id = w_t and notification_type like 'READINESS_%' and variant = 'SELF') <> 0 then
    raise exception 'N3 GAGAL: pekerja tanpa akun mendapat notifikasi SELF';
  end if;
  checks := checks + 2;

  -- N4 READY -> NOT_READY: READINESS_NOT_READY ke Supervisor tim dan HSE Officer Site
  delete from worker_competency where id = wc;
  perform app.readiness_evaluate(w_t, 'EVENT', null);
  select * into e from notification_event where notification_type = 'READINESS_NOT_READY' and entity_id = w_t;
  if e.id is null or not (u_spvtim = any (e.recipient_user_ids)) or not (u_hseo = any (e.recipient_user_ids)) then
    raise exception 'N4 GAGAL: READINESS_NOT_READY %', row_to_json(e);
  end if;
  checks := checks + 1;

  -- N5 pekerja dengan akun: SELF ke dirinya; CONDITIONAL (kompetensi H-10)
  insert into worker_competency (organization_id, site_id, worker_id, competency_id, valid_from, valid_until, created_by,
                                 verification_status, verified_by, verified_at)
  select org_a, site_id, w_self, cmp, today - 10, today + 10, u_hseo, 'VERIFIED', u_mgr, now() from worker where id = w_self;
  perform app.readiness_evaluate(w_self, 'EVENT', null);
  select * into e from notification_event where notification_type = 'READINESS_CONDITIONAL' and entity_id = w_self and variant = 'SELF';
  if e.id is null or e.recipient_user_ids <> array[u_wrk] or e.payload->>'link' <> '/profile' then
    raise exception 'N5 GAGAL: SELF %', row_to_json(e);
  end if;
  checks := checks + 1;

  -- N6 pekerja menjadi tidak aktif: tidak ada notifikasi
  select count(*) into n from notification_event where entity_id = w_t and notification_type like 'READINESS_%';
  update worker set worker_status = 'INACTIVE' where id = w_t;
  perform app.readiness_evaluate(w_t, 'EVENT', null);
  if (select count(*) from notification_event where entity_id = w_t and notification_type like 'READINESS_%') <> n then
    raise exception 'N6 GAGAL: notifikasi saat pekerja nonaktif';
  end if;
  checks := checks + 1;

  -- N7 diproses menjadi notifikasi: prioritas sesuai jenis, isi tanpa nama syarat atau detail medis
  perform app.notification_process(1000);
  select * into e from notification where notification_type = 'READINESS_NOT_READY' and entity_id = w_t and recipient_user_id = u_hseo;
  if e.id is null or e.priority <> 'HIGH' or e.body !~ 'Tidak siap' or e.body ~* 'kompetensi|medical|mcu|UJI-NTF'
     or e.link <> '/workers/' || w_t or e.title !~ (select full_name from worker where id = w_t) then
    raise exception 'N7 GAGAL: notifikasi %', row_to_json(e);
  end if;
  if (select priority from notification where notification_type = 'READINESS_READY' and entity_id = w_t limit 1) <> 'LOW'
     or (select priority from notification where notification_type = 'READINESS_CONDITIONAL' and entity_id = w_self limit 1) <> 'MEDIUM' then
    raise exception 'N7 GAGAL: prioritas READY/CONDITIONAL';
  end if;
  if exists (select 1 from notification where body like '%{%' and notification_type like 'READINESS_%') then
    raise exception 'N7 GAGAL: placeholder tersisa';
  end if;
  checks := checks + 3;

  raise exception 'HASIL_UJI LULUS: % pemeriksaan notifikasi kesiapan (perubahan uji dibatalkan)', checks;
end
$test$;
