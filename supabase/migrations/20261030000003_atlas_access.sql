-- =============================================================================
-- Migration 025: Knowledge Base (AppAtlas) permission
--
-- Adds the `knowledge_base` module to role_permissions so a super admin can tick
-- Knowledge Base -> View for any team role on Settings -> Roles. super_admin needs
-- no row: it may do everything (has_permission).
--
-- Rewritten on 14 Dec 2026 before it was ever applied: the first version wrote to
-- role_permissions.allowed and read profiles.email, and neither column exists.
-- The permission hides the menu and the screen. The generated files themselves
-- are static; who can fetch them is decided by the web host (docs/appatlas.md).
-- =============================================================================

alter table public.role_permissions drop constraint role_permissions_module_check;
alter table public.role_permissions add constraint role_permissions_module_check check (module in (
  'dashboard', 'orders', 'products', 'inventory', 'customers', 'payments',
  'team', 'settings', 'audit', 'reports', 'pricing', 'procurement', 'fulfilment',
  'knowledge_base'
));
