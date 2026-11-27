package cl.duoc.api.gateway.config;

import io.jsonwebtoken.Claims;
import io.jsonwebtoken.JwtException;
import io.jsonwebtoken.JwtParser;
import io.jsonwebtoken.Jwts;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.cloud.gateway.filter.GatewayFilter;
import org.springframework.cloud.gateway.filter.factory.AbstractGatewayFilterFactory;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.http.server.reactive.ServerHttpRequest;
import org.springframework.stereotype.Component;

import javax.crypto.spec.SecretKeySpec;
import java.util.Base64;

/**
 * Valida los tokens JWT emitidos por ms-identidad
 * antes de permitir el acceso a las rutas protegidas.
 */
@Component
public class JwtAuthenticationFilter
        extends AbstractGatewayFilterFactory<JwtAuthenticationFilter.Config> {

    private final JwtParser jwtParser;

    public JwtAuthenticationFilter(
            @Value("${JWT_SECRET}") String secret) {

        super(Config.class);

        byte[] keyBytes = Base64.getDecoder().decode(secret);

        if (keyBytes.length < 32) {
            throw new IllegalStateException(
                    "La clave JWT debe tener al menos 256 bits"
            );
        }

        SecretKeySpec secretKey =
                new SecretKeySpec(keyBytes, "HmacSHA256");

        this.jwtParser = Jwts.parserBuilder()
                .setSigningKey(secretKey)
                .requireIssuer("ms-identidad")
                .build();
    }

    public static class Config {
    }

    @Override
    public GatewayFilter apply(Config config) {

        return (exchange, chain) -> {

            ServerHttpRequest request = exchange.getRequest();

            String authHeader = request.getHeaders()
                    .getFirst(HttpHeaders.AUTHORIZATION);

            // Verifica que la solicitud contenga un token Bearer.
            if (authHeader == null
                    || !authHeader.startsWith("Bearer ")) {

                exchange.getResponse()
                        .setStatusCode(HttpStatus.UNAUTHORIZED);

                return exchange.getResponse().setComplete();
            }

            String token = authHeader.substring(7);

            try {

                // Valida la firma, el emisor y la expiración del JWT.
                Claims claims = jwtParser
                        .parseClaimsJws(token)
                        .getBody();

                Integer idCuenta =
                        claims.get("idCuenta", Integer.class);

                if (idCuenta == null || idCuenta <= 0
                        || claims.getExpiration() == null) {

                    exchange.getResponse()
                            .setStatusCode(HttpStatus.UNAUTHORIZED);

                    return exchange.getResponse().setComplete();
                }

                // Propaga el identificador autenticado al microservicio.
                ServerHttpRequest modifiedRequest = request.mutate()
                        .headers(headers -> headers.set(
                                "X-User-Id",
                                idCuenta.toString()
                        ))
                        .build();

                return chain.filter(
                        exchange.mutate()
                                .request(modifiedRequest)
                                .build()
                );

            } catch (JwtException | IllegalArgumentException e) {

                exchange.getResponse()
                        .setStatusCode(HttpStatus.UNAUTHORIZED);

                return exchange.getResponse().setComplete();
            }
        };
    }
}