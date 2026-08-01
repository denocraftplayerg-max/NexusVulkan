#!/bin/bash
set -e

# Detecta a pasta do NexusApiCore
TARGET_DIR=""
if [ -d "$HOME/NexusApiCore" ]; then
    TARGET_DIR="$HOME/NexusApiCore"
elif [ -d "$HOME/NexusApiCoreProject" ]; then
    TARGET_DIR="$HOME/NexusApiCoreProject"
else
    echo "❌ Erro: Diretório do NexusApiCore não encontrado!"
    exit 1
fi

echo "📂 Aplicando modificações em: $TARGET_DIR"
cd "$TARGET_DIR"

# 1. Criar IGraphicsContextProvider.kt
mkdir -p src/main/kotlin/com/nexus/api/core/context
cat << 'KOTLIN' > src/main/kotlin/com/nexus/api/core/context/IGraphicsContextProvider.kt
package com.nexus.api.core.context

/**
 * Contrato de Provedor de Contexto Gráfico.
 * Permite que mods (como Vulkan/OpenGLES) assumam o controle da criação de janelas e renderização.
 */
interface IGraphicsContextProvider {
    val contextType: ContextType

    /**
     * Executado ANTES do glfwCreateWindow.
     * Ideal para configurar glfwWindowHint (ex: GLFW_NO_API para Vulkan).
     */
    fun onBeforeWindowCreation()

    /**
     * Executado LOGO APÓS a janela GLFW ser criada.
     * @param windowHandle Endereço de memória (long) da janela GLFW
     */
    fun onWindowCreated(windowHandle: Long)

    /**
     * Executado no RenderSystem.initRenderer para inicializar os drivers e pipelines nativos.
     */
    fun initGraphicsEngine()
}
KOTLIN

# 2. Atualizar GraphicsContextRegistry.kt
mkdir -p src/main/kotlin/com/nexus/api/core/domain/graphics/subsystems
cat << 'KOTLIN' > src/main/kotlin/com/nexus/api/core/domain/graphics/subsystems/GraphicsContextRegistry.kt
package com.nexus.api.core.domain.graphics.subsystems

import com.nexus.api.core.base.AbstractNexusRegistry
import com.nexus.api.core.context.ContextType
import com.nexus.api.core.context.IGraphicsContextProvider
import com.nexus.api.core.control.OverrideMode

object GraphicsContextRegistry : AbstractNexusRegistry<IGraphicsContextProvider>() {

    @Volatile
    var requestedContextType: ContextType = ContextType.OPENGL_CORE
        private set

    /**
     * Solicita alteração do contexto nativo de exibição.
     */
    @Synchronized
    fun requestContext(provider: IGraphicsContextProvider, mode: OverrideMode = OverrideMode.FULL_OVERRIDE) {
        this.requestedContextType = provider.contextType
        register(provider, mode)
    }

    fun isCustomContextRequested(): Boolean {
        return isOverridden() && requestedContextType != ContextType.OPENGL_CORE
    }

    @Synchronized
    override fun unregister() {
        super.unregister()
        this.requestedContextType = ContextType.OPENGL_CORE
    }
}
KOTLIN

# 3. Atualizar WindowMixin.java
mkdir -p src/main/java/com/nexus/api/core/interceptors/graphics
cat << 'JAVA' > src/main/java/com/nexus/api/core/interceptors/graphics/WindowMixin.java
package com.nexus.api.core.interceptors.graphics;

import com.nexus.api.core.context.ContextType;
import com.nexus.api.core.context.IGraphicsContextProvider;
import com.nexus.api.core.domain.graphics.subsystems.GraphicsContextRegistry;
import net.minecraft.client.Window;
import org.lwjgl.glfw.GLFW;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

@Mixin(Window.class)
public abstract class WindowMixin {

    @Shadow public abstract long getWindow();

    @Inject(
        method = "<init>",
        at = @At(
            value = "INVOKE",
            target = "Lorg/lwjgl/glfw/GLFW;glfwCreateWindow(IILjava/lang/CharSequence;JJ)J",
            shift = At.Shift.BEFORE
        )
    )
    private void nac$onBeforeCreateWindow(CallbackInfo ci) {
        if (GraphicsContextRegistry.INSTANCE.isCustomContextRequested()) {
            ContextType type = GraphicsContextRegistry.INSTANCE.getRequestedContextType();

            if (type == ContextType.NO_API_VULKAN) {
                // Interceptação Vulkan: instrui GLFW a NÃO criar contexto OpenGL
                GLFW.glfwWindowHint(GLFW.GLFW_CLIENT_API, GLFW.GLFW_NO_API);
            } else if (type == ContextType.OPENGL_ES) {
                // Interceptação EGL / OpenGL ES
                GLFW.glfwWindowHint(GLFW.GLFW_CLIENT_API, GLFW.GLFW_OPENGL_ES_API);
                GLFW.glfwWindowHint(GLFW.GLFW_CONTEXT_VERSION_MAJOR, 3);
                GLFW.glfwWindowHint(GLFW.GLFW_CONTEXT_VERSION_MINOR, 2);
            }

            IGraphicsContextProvider provider = GraphicsContextRegistry.INSTANCE.getHookOrNull();
            if (provider != null) {
                provider.onBeforeWindowCreation();
            }
        }
    }

    @Inject(
        method = "<init>",
        at = @At(
            value = "INVOKE",
            target = "Lorg/lwjgl/glfw/GLFW;glfwCreateWindow(IILjava/lang/CharSequence;JJ)J",
            shift = At.Shift.AFTER
        )
    )
    private void nac$onAfterCreateWindow(CallbackInfo ci) {
        if (GraphicsContextRegistry.INSTANCE.isCustomContextRequested()) {
            IGraphicsContextProvider provider = GraphicsContextRegistry.INSTANCE.getHookOrNull();
            if (provider != null) {
                provider.onWindowCreated(this.getWindow());
            }
        }
    }
}
JAVA

# 4. Atualizar RenderSystemMixin.java
cat << 'JAVA' > src/main/java/com/nexus/api/core/interceptors/graphics/RenderSystemMixin.java
package com.nexus.api.core.interceptors.graphics;

import com.nexus.api.core.context.IGraphicsContextProvider;
import com.nexus.api.core.domain.graphics.subsystems.GraphicsContextRegistry;
import com.mojang.blaze3d.systems.RenderSystem;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

@Mixin(value = RenderSystem.class, remap = false)
public abstract class RenderSystemMixin {

    @Inject(method = "initRenderer", at = @At("HEAD"), cancellable = true)
    private static void nac$onInitRenderer(int debugVerbosity, boolean debugSync, CallbackInfo ci) {
        if (GraphicsContextRegistry.INSTANCE.isCustomContextRequested()) {
            IGraphicsContextProvider provider = GraphicsContextRegistry.INSTANCE.getHookOrNull();
            if (provider != null) {
                // Redireciona a inicialização do motor gráfico para o provedor customizado (Vulkan/EGL)
                provider.initGraphicsEngine();
                ci.cancel();
            }
        }
    }
}
JAVA

echo "✅ Arquivos do Contexto Vulkan aplicados com sucesso!"
echo "🔄 Testando compilação do projeto com Gradle..."
./gradlew build -x test

