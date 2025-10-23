# -----------------------------------------------------------------
# STAGE 1: Build Stage (Handles Composer and Frontend Assets)
# -----------------------------------------------------------------
FROM php:8.3-cli-alpine AS build

# Install build dependencies: git, npm (for frontend assets), and php extensions libs.
RUN apk update && apk add --no-cache \
    git \
    nodejs \
    npm \
    libzip-dev \
    libpng-dev \
    jpeg-dev \
    # Clear cache in the same RUN command to save space
    && rm -rf /var/cache/apk/*

# Install required PHP extensions for the build
RUN docker-php-ext-configure gd --with-jpeg \
    && docker-php-ext-install pdo pdo_mysql gd zip

# Set the working directory
WORKDIR /app

# Copy only necessary files for dependencies to leverage Docker's build cache
COPY composer.lock composer.json ./
COPY package.json package-lock.json ./

# 1. Install Composer dependencies (production only, no dev)
RUN composer install --no-dev --optimize-autoloader --no-interaction --prefer-dist

# 2. Install NPM/Node dependencies and compile frontend assets (if any)
# REMOVE the next two lines if your Laravel app is API-only or you compile assets externally.
RUN npm install \
    && npm run build

# Copy the rest of the application source code
COPY . .

# Run final Laravel optimization commands
RUN php artisan config:cache \
    && php artisan route:cache \
    && php artisan view:cache

# Set permissions (crucial)
RUN chown -R www-data:www-data /app \
    && chmod -R 775 /app/storage /app/bootstrap/cache

# -----------------------------------------------------------------
# STAGE 2: Production/Runtime Stage (Minimal image)
# -----------------------------------------------------------------
FROM php:8.3-fpm-alpine

# Install only the runtime services (Nginx and Supervisor)
RUN apk update && apk add --no-cache \
    nginx \
    supervisor \
    # Clear cache in the same RUN command to save space
    && rm -rf /var/cache/apk/*

# Copy the entire optimized application from the build stage
COPY --from=build /app /var/www/html

# Set working directory and configure user
WORKDIR /var/www/html

# --- CONFIGURATION FILES INLINE ---

# 1. Create Nginx configuration file
RUN printf '%s\n' \
    'server {' \
    '    listen 80;' \
    '    server_name _;' \
    '    root /var/www/html/public;' \
    '    add_header X-Frame-Options "SAMEORIGIN";' \
    '    add_header X-Content-Type-Options "nosniff";' \
    '    index index.html index.htm index.php;' \
    '    charset utf-8;' \
    '    location / {' \
    '        try_files $uri $uri/ /index.php?$query_string;' \
    '    }' \
    '    location = /favicon.ico { access_log off; log_not_found off; }' \
    '    location = /robots.txt  { access_log off; log_not_found off; }' \
    '    error_page 404 /index.php;' \
    '    location ~ \.php$ {' \
    '        fastcgi_pass 127.0.0.1:9000;' \
    '        fastcgi_index index.php;' \
    '        fastcgi_param SCRIPT_FILENAME $realpath_root$fastcgi_script_name;' \
    '        include fastcgi_params;' \
    '    }' \
    '    location ~ /\.(?!well-known).* {' \
    '        deny all;' \
    '    }' \
    '}' > /etc/nginx/conf.d/default.conf

# 2. Create Supervisor configuration file
RUN printf '%s\n' \
    '[supervisord]' \
    'nodaemon=true' \
    '' \
    '[program:php-fpm]' \
    'command=/usr/sbin/php-fpm8 -F' \
    'autostart=true' \
    'autorestart=true' \
    'priority=5' \
    'stdout_logfile=/dev/stdout' \
    'stdout_logfile_maxbytes=0' \
    'stderr_logfile=/dev/stderr' \
    'stderr_logfile_maxbytes=0' \
    '' \
    '[program:nginx]' \
    'command=/usr/sbin/nginx -g "daemon off;"' \
    'autostart=true' \
    'autorestart=true' \
    'priority=10' \
    'stdout_logfile=/dev/stdout' \
    'stdout_logfile_maxbytes=0' \
    'stderr_logfile=/dev/stderr' \
    'stderr_logfile_maxbytes=0' \
    '' > /etc/supervisord.conf

# 3. Fix the PHP-FPM command name for the current Alpine base (php-fpm8)
# If you use a different PHP version, you may need to adjust "php-fpm8" above.
RUN sed -i 's/php-fpm8/php-fpm/' /etc/supervisord.conf

# --- END CONFIGURATION FILES INLINE ---

# Expose port 80 for Nginx
EXPOSE 80

# The entrypoint script will start supervisord
CMD ["/usr/bin/supervisord", "-c", "/etc/supervisord.conf"]