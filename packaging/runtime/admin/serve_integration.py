"""Integration module: mount admin routes onto laya_mlx serve app.

Import this module BEFORE calling laya_mlx.serve.main() to enable admin API.

Usage:
    # In a wrapper script or startup hook:
    import admin.serve_integration
    from laya_mlx.serve import main
    main()
"""

import logging

logger = logging.getLogger(__name__)


def install_admin_routes():
    """Monkey-patch laya_mlx.serve.create_app to include admin routes.

    This allows the admin API to be mounted without modifying upstream code.
    """
    try:
        from laya_mlx import serve as laya_serve
        from .routes import router as admin_router

        # Store original create_app
        original_create_app = laya_serve.create_app

        def patched_create_app(router=None):
            """Create app with admin routes mounted."""
            # Call original
            app = original_create_app(router)

            # Mount admin router
            app.include_router(admin_router)

            logger.info("Admin API routes mounted at /admin/*")
            return app

        # Replace
        laya_serve.create_app = patched_create_app

        logger.info("Admin routes integration installed")

    except ImportError as e:
        logger.warning(f"Could not install admin routes: {e}")
        raise


# Auto-install on import
install_admin_routes()

# 作为服务入口运行时（`python -m admin.serve_integration`）：先装好路由，
# 再启动服务。Tray 与 laya-ctl 都用这个入口起服务，所以 Admin API 在
# 任何启动方式下都挂载，不依赖 bin/laya-serve 那个 shell 包装器。
if __name__ == "__main__":
    from laya_mlx.serve import main

    main()